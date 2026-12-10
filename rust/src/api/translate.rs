use std::collections::HashMap;
use std::fs;
use std::sync::RwLock;

use anyhow::Result;
use once_cell::sync::Lazy;

use crate::bpe::BpeTokenizer;
use crate::dict::{CompactPhraseDict, decode_gzip_utf8, parse_key_val_map};
use crate::luat_nhan::LuatNhanEngine;
use crate::t2s::trad_to_simp;
use crate::vietphrase::{DictStore, PronounProfile, TranslateOptions, convert_text};

static DICT_STORE: Lazy<RwLock<DictStore>> = Lazy::new(|| RwLock::new(DictStore::default()));
static BPE_CACHE: Lazy<RwLock<HashMap<String, BpeTokenizer>>> =
    Lazy::new(|| RwLock::new(HashMap::new()));

pub struct DictStats {
    pub phien_am_count: usize,
    pub core_count: usize,
    pub pronouns_count: usize,
    pub luat_nhan_count: usize,
    pub viet_phrase_count: usize,
    pub community_names_count: usize,
}

pub struct GlossaryItem {
    pub source: String,
    pub target: String,
    pub is_global: bool,
}

pub struct TranslateOptsDto {
    pub invert_de: bool,
    pub use_luat_nhan: bool,
    pub filter_particles: bool,
    pub pronoun_profile: u8,
}

pub struct BpeMeta {
    pub vocab_size: usize,
    pub eos_id: i32,
}

#[allow(clippy::too_many_arguments)]
pub fn init_dicts(
    phien_am_gz: Vec<u8>,
    xianxia_core: Vec<u8>,
    pronouns_gz: Vec<u8>,
    luat_nhan_gz: Vec<u8>,
    viet_phrase_sorted_path: Option<String>,
    community_names_sorted_path: Option<String>,
    custom_pronouns_sorted_path: Option<String>,
    custom_phien_am_path: Option<String>,
    custom_luat_nhan_path: Option<String>,
) -> Result<DictStats> {
    let phien_am_raw = custom_phien_am_path
        .as_deref()
        .filter(|p| !p.is_empty())
        .and_then(|p| fs::read_to_string(p).ok())
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| decode_gzip_utf8(&phien_am_gz));
    let phien_am_map = parse_key_val_map(&phien_am_raw);
    let mut phien_am = HashMap::with_capacity(phien_am_map.len());
    for (k, v) in phien_am_map {
        if let Some(ch) = k.chars().next()
            && k.chars().count() == 1
        {
            phien_am.insert(ch, v);
        }
    }

    let core_raw = String::from_utf8_lossy(&xianxia_core);
    let core = CompactPhraseDict::from_text(&core_raw);

    let custom_pronouns = custom_pronouns_sorted_path
        .as_deref()
        .filter(|p| !p.is_empty())
        .and_then(|p| fs::read(p).ok())
        .map(CompactPhraseDict::from_sorted_bytes)
        .filter(|d| d.entry_count() > 0);
    let pronouns = custom_pronouns.unwrap_or_else(|| {
        let pronouns_raw = decode_gzip_utf8(&pronouns_gz);
        CompactPhraseDict::from_text(&pronouns_raw)
    });

    let custom_luat_nhan = custom_luat_nhan_path
        .as_deref()
        .filter(|p| !p.is_empty())
        .and_then(|p| fs::read_to_string(p).ok())
        .map(|s| LuatNhanEngine::parse(&s))
        .filter(|e| e.rule_count > 0);
    let luat_nhan = custom_luat_nhan.unwrap_or_else(|| {
        let luat_nhan_raw = decode_gzip_utf8(&luat_nhan_gz);
        LuatNhanEngine::parse(&luat_nhan_raw)
    });

    let viet_phrase = match viet_phrase_sorted_path {
        Some(path) if !path.is_empty() => {
            if let Ok(bytes) = fs::read(path) {
                CompactPhraseDict::from_sorted_bytes(bytes)
            } else {
                CompactPhraseDict::empty()
            }
        }
        _ => CompactPhraseDict::empty(),
    };

    let community_names = match community_names_sorted_path {
        Some(path) if !path.is_empty() => {
            if let Ok(bytes) = fs::read(path) {
                CompactPhraseDict::from_sorted_bytes(bytes)
            } else {
                CompactPhraseDict::empty()
            }
        }
        _ => CompactPhraseDict::empty(),
    };

    let stats = DictStats {
        phien_am_count: phien_am.len(),
        core_count: core.entry_count(),
        pronouns_count: pronouns.entry_count(),
        luat_nhan_count: luat_nhan.rule_count,
        viet_phrase_count: viet_phrase.entry_count(),
        community_names_count: community_names.entry_count(),
    };

    let mut guard = DICT_STORE
        .write()
        .map_err(|_| anyhow::anyhow!("Dict lock poisoned"))?;
    *guard = DictStore {
        phien_am,
        core,
        pronouns,
        viet_phrase,
        community_names,
        luat_nhan,
    };
    Ok(stats)
}

pub fn init_dicts_raw_bytes(
    phien_am: HashMap<String, String>,
    core_bytes: Vec<u8>,
    pronouns_bytes: Vec<u8>,
    viet_phrase_bytes: Vec<u8>,
    community_names_bytes: Vec<u8>,
    luat_nhan_rules: Vec<(String, String, String, String)>,
) -> Result<DictStats> {
    let mut pa_char_map = HashMap::with_capacity(phien_am.len());
    for (k, v) in phien_am {
        if let Some(ch) = k.chars().next()
            && k.chars().count() == 1
        {
            pa_char_map.insert(ch, v);
        }
    }
    let core = CompactPhraseDict::from_sorted_bytes(core_bytes);
    let pronouns = CompactPhraseDict::from_sorted_bytes(pronouns_bytes);
    let viet_phrase = CompactPhraseDict::from_sorted_bytes(viet_phrase_bytes);
    let community_names = CompactPhraseDict::from_sorted_bytes(community_names_bytes);
    let luat_nhan = LuatNhanEngine::from_rules(
        luat_nhan_rules
            .into_iter()
            .map(|(p, s, vp, vs)| crate::luat_nhan::LuatNhanRule::new(p, s, vp, vs))
            .collect(),
    );

    let stats = DictStats {
        phien_am_count: pa_char_map.len(),
        core_count: core.entry_count(),
        pronouns_count: pronouns.entry_count(),
        luat_nhan_count: luat_nhan.rule_count,
        viet_phrase_count: viet_phrase.entry_count(),
        community_names_count: community_names.entry_count(),
    };

    let mut guard = DICT_STORE
        .write()
        .map_err(|_| anyhow::anyhow!("Dict lock poisoned"))?;
    *guard = DictStore {
        phien_am: pa_char_map,
        core,
        pronouns,
        viet_phrase,
        community_names,
        luat_nhan,
    };
    Ok(stats)
}

pub fn translate_chapter(
    title: String,
    paragraphs: Vec<String>,
    options: TranslateOptsDto,
    glossary: Vec<GlossaryItem>,
) -> Result<Vec<String>> {
    let guard = DICT_STORE
        .read()
        .map_err(|_| anyhow::anyhow!("Dict lock poisoned"))?;
    let mut story_names = HashMap::new();
    let mut global_names = HashMap::new();
    for g in glossary {
        let simp_key = trad_to_simp(&g.source).into_owned();
        if g.is_global {
            if simp_key != g.source {
                global_names
                    .entry(simp_key)
                    .or_insert_with(|| g.target.clone());
            }
            global_names.insert(g.source, g.target);
        } else {
            if simp_key != g.source {
                story_names
                    .entry(simp_key)
                    .or_insert_with(|| g.target.clone());
            }
            story_names.insert(g.source, g.target);
        }
    }
    let opts = TranslateOptions {
        invert_de: options.invert_de,
        use_luat_nhan: options.use_luat_nhan,
        filter_particles: options.filter_particles,
        pronoun_profile: match options.pronoun_profile {
            1 => PronounProfile::Modern,
            2 => PronounProfile::Off,
            _ => PronounProfile::Classic,
        },
    };
    let mut out = Vec::with_capacity(paragraphs.len() + 1);
    out.push(convert_text(
        &guard,
        &title,
        &story_names,
        &global_names,
        &opts,
        true,
        true,
    ));
    for p in paragraphs {
        out.push(convert_text(
            &guard,
            &p,
            &story_names,
            &global_names,
            &opts,
            true,
            false,
        ));
    }
    Ok(out)
}

pub fn bpe_load_spm(handle_id: String, bytes: Vec<u8>) -> Result<BpeMeta> {
    let tok = BpeTokenizer::from_sentence_piece_bytes(&bytes)?;
    let meta = BpeMeta {
        vocab_size: tok.id_to_piece.len(),
        eos_id: tok.eos_id,
    };
    let mut guard = BPE_CACHE
        .write()
        .map_err(|_| anyhow::anyhow!("BPE lock poisoned"))?;
    guard.insert(handle_id, tok);
    Ok(meta)
}

pub fn bpe_load_hf_json(handle_id: String, json_str: String) -> Result<BpeMeta> {
    let tok = BpeTokenizer::from_huggingface_json(&json_str)?;
    let meta = BpeMeta {
        vocab_size: tok.id_to_piece.len(),
        eos_id: tok.eos_id,
    };
    let mut guard = BPE_CACHE
        .write()
        .map_err(|_| anyhow::anyhow!("BPE lock poisoned"))?;
    guard.insert(handle_id, tok);
    Ok(meta)
}

pub fn bpe_encode_batch(handle_id: String, texts: Vec<String>) -> Result<Vec<Vec<i32>>> {
    let guard = BPE_CACHE
        .read()
        .map_err(|_| anyhow::anyhow!("BPE lock poisoned"))?;
    let tok = guard
        .get(&handle_id)
        .ok_or_else(|| anyhow::anyhow!("BPE handle chưa được nạp: {handle_id}"))?;
    Ok(texts.iter().map(|t| tok.encode(t, true, 480)).collect())
}

pub fn bpe_decode_batch(handle_id: String, sequences: Vec<Vec<i32>>) -> Result<Vec<String>> {
    let guard = BPE_CACHE
        .read()
        .map_err(|_| anyhow::anyhow!("BPE lock poisoned"))?;
    let tok = guard
        .get(&handle_id)
        .ok_or_else(|| anyhow::anyhow!("BPE handle chưa được nạp: {handle_id}"))?;
    Ok(sequences.iter().map(|s| tok.decode(s)).collect())
}
