use std::collections::{HashMap, HashSet};

use crate::cjk::is_cjk_char;

#[derive(Clone, Debug)]
pub struct LuatNhanRule {
    pub prefix: String,
    pub suffix: String,
    pub viet_prefix: String,
    pub viet_suffix: String,
    pub prefix_chars: Vec<char>,
    pub suffix_chars: Vec<char>,
}

impl LuatNhanRule {
    pub fn new(prefix: String, suffix: String, viet_prefix: String, viet_suffix: String) -> Self {
        let prefix_chars: Vec<char> = prefix.chars().collect();
        let suffix_chars: Vec<char> = suffix.chars().collect();
        Self {
            prefix,
            suffix,
            viet_prefix,
            viet_suffix,
            prefix_chars,
            suffix_chars,
        }
    }

    pub fn render(&self, arg: &str) -> String {
        format!("{}{arg}{}", self.viet_prefix, self.viet_suffix)
            .trim()
            .to_string()
    }
}

#[derive(Clone, Default)]
pub struct LuatNhanEngine {
    by_prefix_first: HashMap<char, Vec<LuatNhanRule>>,
    by_suffix_first: HashMap<char, Vec<LuatNhanRule>>,
    pub rule_count: usize,
}

pub struct AnchoredMatch<'a> {
    pub rule: &'a LuatNhanRule,
    pub arg_start: usize,
    pub arg_end: usize,
    pub total_consumed: usize,
}

impl LuatNhanEngine {
    pub fn empty() -> Self {
        Self::default()
    }

    pub fn parse(raw: &str) -> Self {
        let clean = raw.strip_prefix('\u{FEFF}').unwrap_or(raw);
        let mut rules = Vec::new();
        let mut seen = HashSet::new();

        for line in clean.lines() {
            let t = line.trim();
            if t.is_empty() || t.starts_with('#') || t.starts_with("//") {
                continue;
            }
            let Some(eq) = t.find('=') else { continue };
            let lhs = t[..eq].trim();
            let mut rhs = t[eq + 1..].trim();
            if lhs.is_empty() || rhs.is_empty() {
                continue;
            }
            if let Some(slash) = rhs.find('/')
                && slash > 0
            {
                rhs = rhs[..slash].trim();
            }
            let Some(lhs_ph) = lhs.find("{0}") else {
                continue;
            };
            let Some(rhs_ph) = rhs.find("{0}") else {
                continue;
            };
            let prefix = &lhs[..lhs_ph];
            let suffix = &lhs[lhs_ph + 3..];
            if prefix.is_empty() && suffix.is_empty() {
                continue;
            }
            if !seen.insert(lhs.to_string()) {
                continue;
            }
            rules.push(LuatNhanRule::new(
                prefix.to_string(),
                suffix.to_string(),
                rhs[..rhs_ph].to_string(),
                rhs[rhs_ph + 3..].to_string(),
            ));
        }

        Self::from_rules(rules)
    }

    pub fn from_rules(rules: Vec<LuatNhanRule>) -> Self {
        let mut by_prefix_first: HashMap<char, Vec<LuatNhanRule>> = HashMap::new();
        let mut by_suffix_first: HashMap<char, Vec<LuatNhanRule>> = HashMap::new();
        let rule_count = rules.len();

        for rule in rules {
            if let Some(&first) = rule.prefix_chars.first() {
                by_prefix_first.entry(first).or_default().push(rule);
            } else if let Some(&first) = rule.suffix_chars.first() {
                by_suffix_first.entry(first).or_default().push(rule);
            }
        }

        for list in by_prefix_first.values_mut() {
            list.sort_by(|a, b| {
                (b.prefix_chars.len() + b.suffix_chars.len())
                    .cmp(&(a.prefix_chars.len() + a.suffix_chars.len()))
            });
        }
        for list in by_suffix_first.values_mut() {
            list.sort_by_key(|b| std::cmp::Reverse(b.suffix_chars.len()));
        }

        Self {
            by_prefix_first,
            by_suffix_first,
            rule_count,
        }
    }

    pub fn match_anchored_at<F>(
        &self,
        chars: &[char],
        pos: usize,
        mut match_entity_len: F,
    ) -> Option<AnchoredMatch<'_>>
    where
        F: FnMut(usize) -> usize,
    {
        if pos >= chars.len() || self.by_prefix_first.is_empty() {
            return None;
        }
        let candidates = self.by_prefix_first.get(&chars[pos])?;

        for rule in candidates {
            if !matches_at(chars, pos, &rule.prefix_chars) {
                continue;
            }
            let arg_start = pos + rule.prefix_chars.len();
            if arg_start >= chars.len() {
                continue;
            }

            if rule.suffix_chars.is_empty() {
                let ent_len = match_entity_len(arg_start);
                if ent_len > 0 {
                    return Some(AnchoredMatch {
                        rule,
                        arg_start,
                        arg_end: arg_start + ent_len,
                        total_consumed: rule.prefix_chars.len() + ent_len,
                    });
                }
                continue;
            }

            let ent_len = match_entity_len(arg_start);
            if ent_len > 0 {
                let suf_pos = arg_start + ent_len;
                if matches_at(chars, suf_pos, &rule.suffix_chars) {
                    return Some(AnchoredMatch {
                        rule,
                        arg_start,
                        arg_end: suf_pos,
                        total_consumed: suf_pos + rule.suffix_chars.len() - pos,
                    });
                }
            }

            let max_end = (arg_start + 8).min(chars.len());
            for k in (arg_start + 1)..=max_end {
                if !is_cjk_char(chars[k - 1]) {
                    break;
                }
                if matches_at(chars, k, &rule.suffix_chars) {
                    return Some(AnchoredMatch {
                        rule,
                        arg_start,
                        arg_end: k,
                        total_consumed: k + rule.suffix_chars.len() - pos,
                    });
                }
            }
        }
        None
    }

    pub fn match_suffix_after_entity(
        &self,
        chars: &[char],
        entity_end: usize,
    ) -> Option<(&LuatNhanRule, usize)> {
        if entity_end >= chars.len() || self.by_suffix_first.is_empty() {
            return None;
        }
        let candidates = self.by_suffix_first.get(&chars[entity_end])?;
        for rule in candidates {
            if matches_at(chars, entity_end, &rule.suffix_chars) {
                return Some((rule, rule.suffix_chars.len()));
            }
        }
        None
    }
}

fn matches_at(chars: &[char], pos: usize, pat: &[char]) -> bool {
    if pos + pat.len() > chars.len() {
        return false;
    }
    chars[pos..pos + pat.len()] == *pat
}
