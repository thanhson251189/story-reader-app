use std::collections::HashMap;
use std::io::Read;

use flate2::read::GzDecoder;

/// Từ điển cụm từ Hán -> Việt lưu bằng mảng byte UTF-8 đã sắp xếp + chỉ mục dòng.
/// Tìm kiếm nhị phân trực tiếp trên lát cắt byte, giảm mạnh RAM và tránh GC pause.
#[derive(Clone, Default)]
pub struct CompactPhraseDict {
    bytes: Vec<u8>,
    line_starts: Vec<usize>,
    max_len_by_first_char: HashMap<char, usize>,
}

impl CompactPhraseDict {
    pub fn empty() -> Self {
        Self::default()
    }

    pub fn entry_count(&self) -> usize {
        self.line_starts.len()
    }

    pub fn max_char_len_for_first(&self, first: char) -> usize {
        self.max_len_by_first_char.get(&first).copied().unwrap_or(0)
    }

    pub fn from_pairs<'a, I>(entries: I) -> Self
    where
        I: IntoIterator<Item = (&'a str, &'a str)>,
    {
        let mut encoded: Vec<(Vec<u8>, Vec<u8>)> = Vec::new();
        for (raw_k, raw_v) in entries {
            let k = raw_k.trim();
            let v = normalize_value(raw_v);
            if k.is_empty() || v.is_empty() {
                continue;
            }
            encoded.push((k.as_bytes().to_vec(), v.into_bytes()));
        }
        if encoded.is_empty() {
            return Self::empty();
        }
        encoded.sort_by(|a, b| a.0.cmp(&b.0));
        let mut buf = Vec::with_capacity(encoded.len() * 16);
        for (k, v) in encoded {
            buf.extend_from_slice(&k);
            buf.push(b'\t');
            buf.extend_from_slice(&v);
            buf.push(b'\n');
        }
        Self::from_sorted_bytes(buf)
    }

    pub fn from_text(raw: &str) -> Self {
        let clean = raw.strip_prefix('\u{FEFF}').unwrap_or(raw);
        let mut map: HashMap<String, String> = HashMap::new();
        for line in clean.lines() {
            let t = line.trim();
            if t.is_empty() || t.starts_with('#') || t.starts_with("//") {
                continue;
            }
            let Some(eq) = t.find('=') else { continue };
            let k = t[..eq].trim();
            let v = normalize_value(t[eq + 1..].trim());
            if k.is_empty() || v.is_empty() {
                continue;
            }
            map.insert(k.to_string(), v);
        }
        Self::from_pairs(map.iter().map(|(k, v)| (k.as_str(), v.as_str())))
    }

    pub fn from_sorted_bytes(bytes: Vec<u8>) -> Self {
        if bytes.is_empty() {
            return Self::empty();
        }
        let mut line_starts = Vec::new();
        let mut max_len_by_first_char: HashMap<char, usize> = HashMap::new();

        let mut line_start = 0usize;
        let mut tab_pos: Option<usize> = None;

        let mut record = |start: usize, tab: Option<usize>, end: usize| {
            let Some(t) = tab else { return };
            if t <= start || t >= end {
                return;
            }
            line_starts.push(start);
            let key_str = String::from_utf8_lossy(&bytes[start..t]);
            let mut chars = key_str.chars();
            if let Some(first) = chars.next() {
                let char_len = (1 + chars.count()).min(255);
                let entry = max_len_by_first_char.entry(first).or_insert(0);
                if char_len > *entry {
                    *entry = char_len;
                }
            }
        };

        for (i, &b) in bytes.iter().enumerate() {
            if b == b'\t' && tab_pos.is_none() {
                tab_pos = Some(i);
            } else if b == b'\n' {
                record(line_start, tab_pos, i);
                line_start = i + 1;
                tab_pos = None;
            }
        }
        if line_start < bytes.len() {
            record(line_start, tab_pos, bytes.len());
        }

        Self {
            bytes,
            line_starts,
            max_len_by_first_char,
        }
    }

    pub fn lookup(&self, key: &str) -> Option<&str> {
        let raw = self.lookup_raw(key)?;
        if raw.is_empty() {
            return Some("");
        }
        match raw.find(['/', '¦']) {
            None => Some(raw),
            Some(0) => Some(""),
            Some(idx) => Some(raw[..idx].trim()),
        }
    }

    pub fn lookup_raw(&self, key: &str) -> Option<&str> {
        if self.line_starts.is_empty() || key.is_empty() {
            return None;
        }
        let target = key.as_bytes();
        let mut lo = 0usize;
        let mut hi = self.line_starts.len() - 1;
        while lo <= hi {
            let mid = lo + (hi - lo) / 2;
            let start = self.line_starts[mid];
            let tab = self.find_tab(start)?;
            let cmp = self.bytes[start..tab].cmp(target);
            match cmp {
                std::cmp::Ordering::Equal => {
                    let end = self.find_line_end(tab + 1);
                    return std::str::from_utf8(&self.bytes[tab + 1..end]).ok();
                }
                std::cmp::Ordering::Less => lo = mid + 1,
                std::cmp::Ordering::Greater => {
                    if mid == 0 {
                        break;
                    }
                    hi = mid - 1;
                }
            }
        }
        None
    }

    fn find_tab(&self, from: usize) -> Option<usize> {
        for (i, &b) in self.bytes[from..].iter().enumerate() {
            if b == b'\t' {
                return Some(from + i);
            }
            if b == b'\n' {
                return None;
            }
        }
        None
    }

    fn find_line_end(&self, from: usize) -> usize {
        for (i, &b) in self.bytes[from..].iter().enumerate() {
            if b == b'\n' {
                return from + i;
            }
        }
        self.bytes.len()
    }
}

fn normalize_value(raw_val: &str) -> String {
    let trimmed = raw_val.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let leading_omit = trimmed.starts_with('/') || trimmed.starts_with('¦');
    let mut parts: Vec<&str> = Vec::new();
    for part in trimmed.split(['/', '¦']) {
        let t = part.trim();
        if !t.is_empty() && !parts.contains(&t) {
            parts.push(t);
        }
    }
    if parts.is_empty() {
        return String::new();
    }
    if leading_omit {
        format!("/{}", parts.join("/"))
    } else {
        parts.join("/")
    }
}

pub fn decode_gzip_utf8(bytes: &[u8]) -> String {
    let mut dec = GzDecoder::new(bytes);
    let mut buf = Vec::new();
    if dec.read_to_end(&mut buf).is_ok() {
        String::from_utf8_lossy(&buf).into_owned()
    } else {
        String::from_utf8_lossy(bytes).into_owned()
    }
}

pub fn parse_key_val_map(raw: &str) -> HashMap<String, String> {
    let clean = raw.strip_prefix('\u{FEFF}').unwrap_or(raw);
    let mut out = HashMap::new();
    for line in clean.lines() {
        let t = line.trim();
        if t.is_empty() || t.starts_with('#') || t.starts_with("//") {
            continue;
        }
        let Some(eq) = t.find('=') else { continue };
        let k = t[..eq].trim();
        let mut v = t[eq + 1..].trim();
        if k.is_empty() || v.is_empty() {
            continue;
        }
        if let Some(slash) = v.find(['/', '¦'])
            && slash > 0
        {
            v = v[..slash].trim();
        }
        if !v.is_empty() {
            out.insert(k.to_string(), v.to_string());
        }
    }
    out
}
