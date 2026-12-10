use std::collections::HashMap;

use anyhow::{Context, Result, anyhow};
use serde_json::Value;

#[derive(Clone, Debug)]
pub struct BpeTokenizer {
    pub id_to_piece: Vec<String>,
    pub piece_to_id: HashMap<String, i32>,
    pair_merge_scores: HashMap<String, f64>,
    joined_merge_scores: HashMap<String, f64>,
    pub pad_id: i32,
    pub bos_id: i32,
    pub eos_id: i32,
    pub unk_id: i32,
}

impl BpeTokenizer {
    pub fn from_huggingface_json(json_str: &str) -> Result<Self> {
        let decoded: Value =
            serde_json::from_str(json_str).context("tokenizer.json không hợp lệ")?;
        let model = decoded
            .get("model")
            .and_then(|v| v.as_object())
            .ok_or_else(|| anyhow!("tokenizer.json thiếu mục model"))?;
        let raw_vocab = model
            .get("vocab")
            .and_then(|v| v.as_object())
            .filter(|m| !m.is_empty())
            .ok_or_else(|| anyhow!("tokenizer.json thiếu vocab"))?;

        let mut piece_to_id = HashMap::with_capacity(raw_vocab.len());
        let mut max_id = -1i32;
        for (k, v) in raw_vocab {
            if let Some(id) = v.as_i64() {
                let id32 = id as i32;
                piece_to_id.insert(k.clone(), id32);
                if id32 > max_id {
                    max_id = id32;
                }
            }
        }

        if let Some(added) = decoded.get("added_tokens").and_then(|v| v.as_array()) {
            for item in added {
                if let Some(obj) = item.as_object()
                    && let (Some(content), Some(id)) = (
                        obj.get("content").and_then(|v| v.as_str()),
                        obj.get("id").and_then(|v| v.as_i64()),
                    )
                {
                    let id32 = id as i32;
                    piece_to_id.insert(content.to_string(), id32);
                    if id32 > max_id {
                        max_id = id32;
                    }
                }
            }
        }

        let mut id_to_piece = vec![String::new(); (max_id + 1).max(0) as usize];
        for (k, &id) in &piece_to_id {
            if id >= 0 && (id as usize) < id_to_piece.len() {
                id_to_piece[id as usize] = k.clone();
            }
        }

        let mut pair_merge_scores = HashMap::new();
        if let Some(raw_merges) = model.get("merges").and_then(|v| v.as_array()) {
            for (rank, entry) in raw_merges.iter().enumerate() {
                let (a, b) = if let Some(arr) = entry.as_array()
                    && arr.len() >= 2
                {
                    (
                        arr[0].as_str().map(str::to_string),
                        arr[1].as_str().map(str::to_string),
                    )
                } else if let Some(s) = entry.as_str()
                    && let Some(sp) = s.find(' ')
                    && sp > 0
                    && sp + 1 < s.len()
                {
                    (Some(s[..sp].to_string()), Some(s[sp + 1..].to_string()))
                } else {
                    (None, None)
                };
                if let (Some(a), Some(b)) = (a, b) {
                    pair_merge_scores.insert(format!("{a}\u{0000}{b}"), -(rank as f64));
                }
            }
        }

        let pad_id = piece_to_id.get("<pad>").copied().unwrap_or(0);
        let bos_id = piece_to_id.get("<s>").copied().unwrap_or(1);
        let eos_id = piece_to_id.get("</s>").copied().unwrap_or(2);
        let unk_id = piece_to_id.get("<unk>").copied().unwrap_or(3);

        Ok(Self {
            id_to_piece,
            piece_to_id,
            pair_merge_scores,
            joined_merge_scores: HashMap::new(),
            pad_id,
            bos_id,
            eos_id,
            unk_id,
        })
    }

    pub fn from_sentence_piece_bytes(bytes: &[u8]) -> Result<Self> {
        let mut pieces = Vec::new();
        let mut scores = Vec::new();
        let mut types = Vec::new();

        for f in parse_proto_fields(bytes) {
            if f.field_number == 1 && f.wire_type == 2 {
                let mut piece = String::new();
                let mut score = 0.0f64;
                let mut ptype = 1u64;
                for sf in parse_proto_fields(f.bytes) {
                    match (sf.field_number, sf.wire_type) {
                        (1, 2) => piece = String::from_utf8_lossy(sf.bytes).into_owned(),
                        (2, 5) if sf.bytes.len() >= 4 => {
                            let arr: [u8; 4] = sf.bytes[..4].try_into().unwrap_or([0; 4]);
                            score = f32::from_le_bytes(arr) as f64;
                        }
                        (3, 0) => ptype = sf.varint,
                        _ => {}
                    }
                }
                pieces.push(piece);
                scores.push(score);
                types.push(ptype);
            }
        }

        if pieces.is_empty() {
            return Err(anyhow!("File .spm không chứa piece nào"));
        }

        let mut piece_to_id = HashMap::with_capacity(pieces.len());
        let mut joined_merge_scores = HashMap::new();
        for (i, p) in pieces.iter().enumerate() {
            piece_to_id.entry(p.clone()).or_insert(i as i32);
            if types[i] == 1 && p.chars().count() > 1 {
                joined_merge_scores.insert(p.clone(), scores[i]);
            }
        }

        let pad_id = piece_to_id.get("<pad>").copied().unwrap_or(3);
        let bos_id = piece_to_id.get("<s>").copied().unwrap_or(1);
        let eos_id = piece_to_id.get("</s>").copied().unwrap_or(2);
        let unk_id = piece_to_id.get("<unk>").copied().unwrap_or(0);

        Ok(Self {
            id_to_piece: pieces,
            piece_to_id,
            pair_merge_scores: HashMap::new(),
            joined_merge_scores,
            pad_id,
            bos_id,
            eos_id,
            unk_id,
        })
    }

    pub fn encode(&self, text: &str, append_eos: bool, max_tokens: usize) -> Vec<i32> {
        let normalized = normalize_sentence_piece_input(text);
        if normalized.is_empty() {
            return Vec::new();
        }
        let max_content = if append_eos {
            max_tokens.saturating_sub(1).max(1)
        } else {
            max_tokens
        };
        let mut out = Vec::new();

        for word in normalized.split(' ') {
            if word.is_empty() || out.len() >= max_content {
                continue;
            }
            let mut syms: Vec<String> = Vec::with_capacity(word.chars().count() + 1);
            syms.push("\u{2581}".to_string());
            for ch in word.chars() {
                syms.push(ch.to_string());
            }

            while syms.len() >= 2 {
                let mut best_idx: Option<usize> = None;
                let mut best_score = f64::NEG_INFINITY;
                for i in 0..(syms.len() - 1) {
                    let pair_key = format!("{}\u{0000}{}", syms[i], syms[i + 1]);
                    let score = self.pair_merge_scores.get(&pair_key).copied().or_else(|| {
                        let joined = format!("{}{}", syms[i], syms[i + 1]);
                        self.joined_merge_scores.get(&joined).copied()
                    });
                    if let Some(sc) = score
                        && sc > best_score
                    {
                        best_score = sc;
                        best_idx = Some(i);
                    }
                }
                let Some(idx) = best_idx else { break };
                let merged = format!("{}{}", syms[idx], syms[idx + 1]);
                syms[idx] = merged;
                syms.remove(idx + 1);
            }

            for sym in syms {
                if out.len() >= max_content {
                    break;
                }
                if let Some(&id) = self.piece_to_id.get(&sym) {
                    out.push(id);
                    continue;
                }
                for b in sym.as_bytes() {
                    if out.len() >= max_content {
                        break;
                    }
                    let token = format!("<0x{b:02X}>");
                    out.push(self.piece_to_id.get(&token).copied().unwrap_or(self.unk_id));
                }
            }
        }

        if out.is_empty() {
            return Vec::new();
        }
        if append_eos {
            out.push(self.eos_id);
        }
        out
    }

    pub fn decode(&self, ids: &[i32]) -> String {
        if ids.is_empty() {
            return String::new();
        }
        let mut out = String::new();
        let mut byte_buf: Vec<u8> = Vec::new();

        let flush_bytes = |out: &mut String, byte_buf: &mut Vec<u8>| {
            if byte_buf.is_empty() {
                return;
            }
            out.push_str(&String::from_utf8_lossy(byte_buf));
            byte_buf.clear();
        };

        for &id in ids {
            if id < 0 || (id as usize) >= self.id_to_piece.len() {
                continue;
            }
            if id == self.pad_id || id == self.bos_id || id == self.eos_id || id == self.unk_id {
                continue;
            }
            let piece = &self.id_to_piece[id as usize];
            if piece.is_empty()
                || piece == "<pad>"
                || piece == "<s>"
                || piece == "</s>"
                || piece == "<unk>"
            {
                continue;
            }
            if let Some(hex) = parse_byte_token(piece) {
                byte_buf.push(hex);
                continue;
            }
            flush_bytes(&mut out, &mut byte_buf);
            out.push_str(piece);
        }
        flush_bytes(&mut out, &mut byte_buf);

        let text = out.replace('\u{2581}', " ");
        text.strip_prefix(' ').unwrap_or(&text).to_string()
    }
}

fn parse_byte_token(piece: &str) -> Option<u8> {
    let inner = piece.strip_prefix("<0x")?.strip_suffix('>')?;
    if inner.len() != 2 {
        return None;
    }
    u8::from_str_radix(inner, 16).ok()
}

fn normalize_sentence_piece_input(text: &str) -> String {
    let mut sb = String::with_capacity(text.len());
    for ch in text.chars() {
        let r = ch as u32;
        if (0x0001..=0x0008).contains(&r)
            || r == 0x000B
            || (0x000E..=0x001F).contains(&r)
            || r == 0x007F
        {
            continue;
        }
        if r == 0x3000 || r == 0x00A0 || r == 0xFEFF {
            sb.push(' ');
        } else if r == 0x2026 {
            sb.push_str("...");
        } else if (0xFF01..=0xFF5D).contains(&r) {
            if let Some(mapped) = char::from_u32(r - 0xFEE0) {
                sb.push(mapped);
            }
        } else {
            sb.push(ch);
        }
    }
    sb.split_whitespace().collect::<Vec<_>>().join(" ")
}

struct ProtoField<'a> {
    field_number: u64,
    wire_type: u64,
    varint: u64,
    bytes: &'a [u8],
}

fn parse_proto_fields(buf: &[u8]) -> Vec<ProtoField<'_>> {
    let mut fields = Vec::new();
    let mut pos = 0usize;
    while pos < buf.len() {
        let (tag, next_pos) = read_varint(buf, pos);
        pos = next_pos;
        let field_number = tag >> 3;
        let wire_type = tag & 0x07;
        match wire_type {
            0 => {
                let (v, p2) = read_varint(buf, pos);
                pos = p2;
                fields.push(ProtoField {
                    field_number,
                    wire_type: 0,
                    varint: v,
                    bytes: &[],
                });
            }
            1 => {
                if pos + 8 > buf.len() {
                    break;
                }
                fields.push(ProtoField {
                    field_number,
                    wire_type: 1,
                    varint: 0,
                    bytes: &buf[pos..pos + 8],
                });
                pos += 8;
            }
            2 => {
                let (len, p2) = read_varint(buf, pos);
                pos = p2;
                let len_usize = len as usize;
                if pos + len_usize > buf.len() {
                    break;
                }
                fields.push(ProtoField {
                    field_number,
                    wire_type: 2,
                    varint: 0,
                    bytes: &buf[pos..pos + len_usize],
                });
                pos += len_usize;
            }
            5 => {
                if pos + 4 > buf.len() {
                    break;
                }
                fields.push(ProtoField {
                    field_number,
                    wire_type: 5,
                    varint: 0,
                    bytes: &buf[pos..pos + 4],
                });
                pos += 4;
            }
            _ => break,
        }
    }
    fields
}

fn read_varint(buf: &[u8], mut pos: usize) -> (u64, usize) {
    let mut shift = 0u32;
    let mut value = 0u64;
    while pos < buf.len() {
        let b = buf[pos];
        pos += 1;
        value |= ((b & 0x7F) as u64) << shift;
        if (b & 0x80) == 0 {
            return (value, pos);
        }
        shift = (shift + 7).min(63);
    }
    (value, pos)
}
