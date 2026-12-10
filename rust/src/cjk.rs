pub fn is_cjk_char(c: char) -> bool {
    let r = c as u32;
    (0x4E00..=0x9FFF).contains(&r)
        || (0x3400..=0x4DBF).contains(&r)
        || (0xF900..=0xFAFF).contains(&r)
        || (0x20000..=0x2A6DF).contains(&r)
}

pub fn cjk_stats(text: &str) -> (usize, usize) {
    let mut cjk = 0usize;
    let mut non_space = 0usize;
    for ch in text.chars() {
        let r = ch as u32;
        if r <= 0x20 || r == 0x3000 || r == 0x00A0 {
            continue;
        }
        non_space += 1;
        if is_cjk_char(ch) {
            cjk += 1;
        }
    }
    (cjk, non_space)
}

pub fn parse_chinese_number(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(arabic) = s.parse::<i64>() {
        return Some(arabic);
    }

    let mut total: i64 = 0;
    let mut section: i64 = 0;
    let mut current: i64 = 0;
    let mut seen_digit = false;

    for ch in s.chars() {
        let digit = match ch {
            '零' | '〇' => Some(0),
            '一' | '壹' => Some(1),
            '二' | '贰' | '两' | '兩' => Some(2),
            '三' | '叁' => Some(3),
            '四' | '肆' => Some(4),
            '五' | '伍' => Some(5),
            '六' | '陆' => Some(6),
            '七' | '柒' => Some(7),
            '八' | '捌' => Some(8),
            '九' | '玖' => Some(9),
            _ => None,
        };
        if let Some(d) = digit {
            current = d;
            seen_digit = true;
            continue;
        }

        let unit = match ch {
            '十' | '拾' => Some(10),
            '百' | '佰' => Some(100),
            '千' | '仟' => Some(1000),
            _ => None,
        };
        if let Some(u) = unit {
            if current == 0 && !seen_digit && u == 10 {
                current = 1;
            }
            section += current * u;
            current = 0;
            seen_digit = false;
            continue;
        }
        if ch == '万' || ch == '萬' {
            section = (section + current) * 10_000;
            total += section;
            section = 0;
            current = 0;
            seen_digit = false;
            continue;
        }
        if ch == '亿' || ch == '億' {
            section = (section + current) * 100_000_000;
            total += section;
            section = 0;
            current = 0;
            seen_digit = false;
            continue;
        }
        return None;
    }
    Some(total + section + current)
}

fn is_cn_num_char(ch: char) -> bool {
    matches!(
        ch,
        '0'..='9'
            | '零'
            | '〇'
            | '一'
            | '壹'
            | '二'
            | '贰'
            | '两'
            | '兩'
            | '三'
            | '叁'
            | '四'
            | '肆'
            | '五'
            | '伍'
            | '六'
            | '陆'
            | '七'
            | '柒'
            | '八'
            | '捌'
            | '九'
            | '玖'
            | '十'
            | '拾'
            | '百'
            | '佰'
            | '千'
            | '仟'
            | '万'
            | '萬'
            | '亿'
            | '億'
    )
}

pub fn normalize_chapter_heading(title: &str) -> String {
    let trimmed_start = title.trim_start();
    let mut chars = trimmed_start.char_indices();
    let Some((_, first)) = chars.next() else {
        return title.to_string();
    };
    if first != '第' {
        return title.to_string();
    }

    let mut rest_str = &trimmed_start[first.len_utf8()..];
    rest_str = rest_str.trim_start();
    let mut num_end = 0usize;
    for (idx, ch) in rest_str.char_indices() {
        if is_cn_num_char(ch) {
            num_end = idx + ch.len_utf8();
        } else {
            break;
        }
    }
    if num_end == 0 {
        return title.to_string();
    }
    let num_part = &rest_str[..num_end];
    let after_num = rest_str[num_end..].trim_start();
    let Some(unit_ch) = after_num.chars().next() else {
        return title.to_string();
    };
    let label = match unit_ch {
        '回' => "Hồi",
        '卷' | '部' => "Quyển",
        '节' | '節' => "Tiết",
        '篇' => "Thiên",
        '章' | '集' => "Chương",
        _ => return title.to_string(),
    };
    let Some(n) = parse_chinese_number(num_part) else {
        return title.to_string();
    };
    let mut tail = &after_num[unit_ch.len_utf8()..];
    tail = tail.trim_start_matches(|c: char| {
        c.is_whitespace() || matches!(c, ':' | '：' | '-' | '–' | '—' | '.')
    });
    let rest = tail.trim();
    if rest.is_empty() {
        format!("{label} {n}")
    } else {
        format!("{label} {n}: {rest}")
    }
}

pub fn normalize_punctuation(input: &str, capitalize_after_colon: bool) -> String {
    if input.is_empty() {
        return String::new();
    }
    let mut s = String::with_capacity(input.len() + 16);
    let mut chars = input.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '。' => s.push_str(". "),
            '，' | '、' => s.push_str(", "),
            '！' => s.push_str("! "),
            '？' => s.push_str("? "),
            '：' => s.push_str(": "),
            '；' => s.push_str("; "),
            '…' => {
                if chars.peek() == Some(&'…') {
                    chars.next();
                }
                s.push_str("... ");
            }
            '—' => {
                if chars.peek() == Some(&'—') {
                    chars.next();
                    s.push_str(" — ");
                } else {
                    s.push('—');
                }
            }
            '「' | '『' => s.push('“'),
            '」' | '』' => s.push('”'),
            '‘' | '’' => s.push('\''),
            '（' => s.push_str(" ("),
            '）' => s.push_str(") "),
            '【' => s.push_str(" ["),
            '】' => s.push_str("] "),
            '《' => s.push_str(" «"),
            '》' => s.push_str("» "),
            '\u{3000}' => s.push(' '),
            _ => s.push(ch),
        }
    }

    let s = collapse_horiz_spaces(&s);
    let s = remove_space_before_punct(&s);
    let s = remove_quote_open_space(&s);
    let s = remove_quote_close_space(&s);
    let s = ensure_space_after_punct(&s);
    let s = s.replace(['“', '”'], "\"");
    let s = collapse_horiz_spaces(&s);
    capitalize_sentences(s.trim(), capitalize_after_colon)
}

fn collapse_horiz_spaces(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_space = false;
    for ch in s.chars() {
        if ch == ' ' || ch == '\t' {
            if !in_space {
                out.push(' ');
                in_space = true;
            }
        } else {
            in_space = false;
            out.push(ch);
        }
    }
    out
}

fn remove_space_before_punct(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < chars.len() {
        if chars[i].is_whitespace() {
            let mut j = i + 1;
            while j < chars.len() && chars[j].is_whitespace() {
                j += 1;
            }
            if j < chars.len()
                && matches!(
                    chars[j],
                    ',' | '.' | ';' | ':' | '!' | '?' | '…' | ')' | ']' | '”'
                )
            {
                i = j;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

fn remove_quote_open_space(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < chars.len() {
        out.push(chars[i]);
        if matches!(chars[i], '“' | '(' | '[') {
            let mut j = i + 1;
            while j < chars.len() && chars[j].is_whitespace() {
                j += 1;
            }
            i = j;
            continue;
        }
        i += 1;
    }
    out
}

fn remove_quote_close_space(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < chars.len() {
        if chars[i].is_whitespace() {
            let mut j = i + 1;
            while j < chars.len() && chars[j].is_whitespace() {
                j += 1;
            }
            if j < chars.len() && matches!(chars[j], '”' | ')' | ']') {
                i = j;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

fn ensure_space_after_punct(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len() + 8);
    for (i, &ch) in chars.iter().enumerate() {
        out.push(ch);
        if matches!(ch, ',' | '.' | ';' | ':' | '!' | '?')
            && let Some(&next) = chars.get(i + 1)
            && !next.is_whitespace()
            && !matches!(
                next,
                '"' | '”' | '’' | ')' | ']' | ',' | '.' | ';' | ':' | '!' | '?' | '…' | '0'..='9'
            )
        {
            out.push(' ');
        }
    }
    out
}

fn is_letter(ch: char) -> bool {
    ch.is_alphabetic()
}

fn capitalize_sentences(s: &str, capitalize_after_colon: bool) -> String {
    if s.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(s.len());
    let mut cap_next = true;
    for ch in s.chars() {
        if cap_next && is_letter(ch) {
            for up in ch.to_uppercase() {
                out.push(up);
            }
            cap_next = false;
            continue;
        }
        out.push(ch);
        if ch == '.'
            || ch == '!'
            || ch == '?'
            || ch == '\n'
            || (capitalize_after_colon && ch == ':')
        {
            cap_next = true;
        } else if !matches!(ch, ' ' | '"' | '\'' | '(' | '[') {
            cap_next = false;
        }
    }
    out
}
