use std::collections::HashMap;

use story_core::bpe::BpeTokenizer;
use story_core::cjk::{normalize_chapter_heading, normalize_punctuation, parse_chinese_number};
use story_core::dict::CompactPhraseDict;
use story_core::luat_nhan::LuatNhanEngine;
use story_core::vietphrase::{DictStore, TranslateOptions, convert_text};

#[test]
fn golden_cjk_heading_and_numbers() {
    assert_eq!(parse_chinese_number("123"), Some(123));
    assert_eq!(parse_chinese_number("一百二十三"), Some(123));
    assert_eq!(parse_chinese_number("两千零五"), Some(2005));
    assert_eq!(parse_chinese_number("十五"), Some(15));

    assert_eq!(
        normalize_chapter_heading("第123章 剑指苍穹"),
        "Chương 123: 剑指苍穹"
    );
    assert_eq!(
        normalize_chapter_heading("第一百零八回：风起"),
        "Hồi 108: 风起"
    );
    assert_eq!(
        normalize_punctuation("你好，世界！“这是什么？”", false),
        "你好, 世界! \"这是什么?\""
    );
}

#[test]
fn golden_vietphrase_luat_nhan_and_de_inversion() {
    let mut phien_am = HashMap::new();
    for (k, v) in [
        ('天', "thiên"),
        ('道', "đạo"),
        ('之', "chi"),
        ('剑', "kiếm"),
        ('的', "đích"),
        ('人', "nhân"),
        ('很', "rất"),
        ('强', "cường"),
        ('了', "liễu"),
        ('风', "phong"),
    ] {
        phien_am.insert(k, v.to_string());
    }
    let viet_phrase = CompactPhraseDict::from_pairs([
        ("天空", "bầu trời"),
        ("剑法", "kiếm pháp"),
        ("强大", "cường đại"),
        ("弟子", "đệ tử"),
    ]);
    let pronouns = CompactPhraseDict::from_pairs([("我", "ta"), ("他", "hắn")]);
    let luat_nhan = LuatNhanEngine::parse("在{0}心中=trong lòng {0}\n{0}之名=danh tiếng {0}");
    let dict = DictStore {
        phien_am,
        core: CompactPhraseDict::empty(),
        pronouns,
        viet_phrase,
        community_names: CompactPhraseDict::empty(),
        luat_nhan,
    };

    let mut story_names = HashMap::new();
    story_names.insert("韩立".to_string(), "Hàn Lập".to_string());

    let opts = TranslateOptions::default();
    let out1 = convert_text(
        &dict,
        "韩立的剑法很强大。",
        &story_names,
        &HashMap::new(),
        &opts,
        true,
        false,
    );
    assert_eq!(out1, "Kiếm pháp của Hàn Lập rất cường đại.");

    let out2 = convert_text(
        &dict,
        "在韩立心中，我之名很强。",
        &story_names,
        &HashMap::new(),
        &opts,
        true,
        false,
    );
    assert_eq!(out2, "Trong lòng Hàn Lập, danh tiếng ta rất cường.");
}

#[test]
fn golden_bpe_hf_json_and_spm_roundtrip() {
    let json = r#"{
      "model": {
        "type": "BPE",
        "vocab": {
          "<pad>": 0, "<s>": 1, "</s>": 2, "<unk>": 3,
          "\u2581": 4, "h": 5, "i": 6, "\u2581h": 7, "\u2581hi": 8,
          "<0x21>": 9
        },
        "merges": ["\u2581 h", "\u2581h i"]
      }
    }"#;
    let tok = BpeTokenizer::from_huggingface_json(json).expect("parse hf json");
    let ids = tok.encode("hi!", true, 480);
    assert_eq!(ids, vec![8, 9, 2]);
    assert_eq!(tok.decode(&ids), "hi!");
}
