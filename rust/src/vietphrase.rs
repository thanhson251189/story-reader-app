use std::collections::{HashMap, HashSet};

use once_cell::sync::Lazy;

use crate::cjk::{cjk_stats, is_cjk_char, normalize_chapter_heading, normalize_punctuation};
use crate::dict::CompactPhraseDict;
use crate::luat_nhan::LuatNhanEngine;
use crate::t2s::trad_to_simp;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PronounProfile {
    Classic,
    Modern,
    Off,
}

#[derive(Clone, Default)]
pub struct DictStore {
    pub phien_am: HashMap<char, String>,
    pub core: CompactPhraseDict,
    pub pronouns: CompactPhraseDict,
    pub viet_phrase: CompactPhraseDict,
    pub community_names: CompactPhraseDict,
    pub luat_nhan: LuatNhanEngine,
}

#[derive(Clone, Debug)]
pub struct TranslateOptions {
    pub invert_de: bool,
    pub use_luat_nhan: bool,
    pub filter_particles: bool,
    pub pronoun_profile: PronounProfile,
}

impl Default for TranslateOptions {
    fn default() -> Self {
        Self {
            invert_de: true,
            use_luat_nhan: true,
            filter_particles: true,
            pronoun_profile: PronounProfile::Classic,
        }
    }
}

const FALLBACK_MAX_NAME_LEN: usize = 24;
const MAX_GRAMMAR_DEPTH: usize = 2;
const DE_MARKER: &str = "\u{0000}DE\u{0000}";

static MODERN_PRONOUNS: Lazy<CompactPhraseDict> = Lazy::new(|| {
    CompactPhraseDict::from_pairs([
        ("我", "tôi"),
        ("你", "bạn"),
        ("他", "anh ấy"),
        ("她", "cô ấy"),
        ("它", "nó"),
        ("您", "ngài"),
        ("咱", "mình"),
        ("咱们", "chúng mình"),
        ("我们", "chúng tôi"),
        ("你们", "các bạn"),
        ("他们", "họ"),
        ("她们", "họ"),
        ("它们", "chúng"),
        ("人家", "người ta"),
        ("自己", "bản thân"),
        ("老师", "thầy"),
        ("同学", "bạn học"),
        ("同学们", "các bạn học"),
        ("爸", "bố"),
        ("爸爸", "bố"),
        ("老爸", "bố"),
        ("妈", "mẹ"),
        ("妈妈", "mẹ"),
        ("老妈", "mẹ"),
        ("老婆", "vợ"),
        ("老公", "chồng"),
        ("哥", "anh"),
        ("哥哥", "anh trai"),
        ("姐", "chị"),
        ("姐姐", "chị gái"),
        ("弟", "em trai"),
        ("弟弟", "em trai"),
        ("妹", "em gái"),
        ("妹妹", "em gái"),
        ("兄弟", "anh em"),
        ("朋友", "bạn bè"),
        ("先生", "anh"),
        ("女士", "chị"),
        ("小姐", "cô"),
        ("老板", "sếp"),
    ])
});

static MODERN_VOCAB: Lazy<CompactPhraseDict> = Lazy::new(|| {
    CompactPhraseDict::from_pairs([
        ("手机", "điện thoại"),
        ("信息", "tin nhắn"),
        ("消息", "tin nhắn"),
        ("兼职", "việc làm thêm"),
        ("手术费", "tiền phẫu thuật"),
        ("面试", "phỏng vấn"),
        ("微信", "WeChat"),
        ("电脑", "máy tính"),
        ("公司", "công ty"),
        ("医院", "bệnh viện"),
        ("屏幕", "màn hình"),
        ("成绩", "thành tích"),
        ("收起", "cất"),
        ("收回", "cất lại"),
        ("紧张", "lo lắng"),
        ("事情", "chuyện"),
        ("新闻", "tin tức"),
        ("上班", "đi làm"),
        ("下班", "tan làm"),
        ("加班", "tăng ca"),
        ("工资", "tiền lương"),
        ("房租", "tiền thuê nhà"),
        ("外卖", "đồ ăn giao tận nơi"),
        ("快递", "chuyển phát nhanh"),
        ("视频", "video"),
        ("电话", "điện thoại"),
        ("短信", "tin nhắn"),
        ("网络", "mạng"),
        ("软件", "phần mềm"),
        ("学校", "trường học"),
        ("大学", "đại học"),
        ("高考", "thi đại học"),
        ("地铁", "tàu điện ngầm"),
        ("公交", "xe buýt"),
        ("出租车", "taxi"),
        ("打车", "bắt xe"),
        ("机票", "vé máy bay"),
        ("酒店", "khách sạn"),
        ("公寓", "căn hộ"),
        ("小区", "khu chung cư"),
        ("超市", "siêu thị"),
        ("咖啡", "cà phê"),
        ("奶茶", "trà sữa"),
        ("红包", "lì xì"),
        ("转账", "chuyển khoản"),
        ("银行卡", "thẻ ngân hàng"),
        ("支付宝", "Alipay"),
        ("朋友圈", "trang cá nhân"),
        ("直播", "livestream"),
        ("热搜", "top tìm kiếm"),
        ("粉丝", "người hâm mộ"),
        ("博主", "blogger"),
        ("网红", "người nổi tiếng mạng"),
        ("弹幕", "bình luận chạy"),
        ("视频通话", "gọi video"),
        ("语音", "tin nhắn thoại"),
        ("群聊", "nhóm chat"),
        ("老板娘", "bà chủ"),
        ("同事", "đồng nghiệp"),
        ("领导", "lãnh đạo"),
        ("客户", "khách hàng"),
        ("合同", "hợp đồng"),
        ("辞职", "nghỉ việc"),
        ("实习", "thực tập"),
        ("简历", "hồ sơ xin việc"),
        ("请假", "xin nghỉ phép"),
        ("出差", "đi công tác"),
        ("开会", "họp"),
        ("项目", "dự án"),
        ("警察", "cảnh sát"),
        ("派出所", "đồn công an"),
        ("监控", "camera giám sát"),
        ("身份证", "căn cước công dân"),
        ("驾照", "bằng lái xe"),
        ("空调", "điều hòa"),
        ("冰箱", "tủ lạnh"),
        ("电梯", "thang máy"),
        ("保安", "bảo vệ"),
        ("物业", "ban quản lý"),
        ("房东", "chủ nhà"),
        ("室友", "bạn cùng phòng"),
        ("闺蜜", "bạn thân"),
        ("男朋友", "bạn trai"),
        ("女朋友", "bạn gái"),
        ("相亲", "xem mắt"),
        ("分手", "chia tay"),
        ("结婚", "kết hôn"),
        ("离婚", "ly hôn"),
        ("游戏", "trò chơi"),
        ("氪金", "nạp tiền"),
        ("挂科", "trượt môn"),
        ("作业", "bài tập"),
        ("考试", "kỳ thi"),
        ("学霸", "học bá"),
        ("班主任", "giáo viên chủ nhiệm"),
        ("校长", "hiệu trưởng"),
        ("宿舍", "ký túc xá"),
        ("食堂", "căng tin"),
    ])
});

static DE_LEFT_MODIFIERS: Lazy<HashSet<&'static str>> = Lazy::new(|| {
    HashSet::from([
        "rất",
        "cực",
        "cực kỳ",
        "vô cùng",
        "không",
        "chưa",
        "nhất",
        "càng",
        "đã",
        "đang",
        "từng",
        "vừa",
        "mới",
        "quá",
        "hơi",
        "khá",
        "thật",
        "vô số",
        "toàn bộ",
        "tất cả",
        "những",
        "màu",
        "màu đen",
        "màu trắng",
        "màu đỏ",
        "màu xanh",
        "màu vàng",
        "màu tím",
        "màu bạc",
        "băng lãnh",
        "lạnh lẽo",
        "nóng rực",
        "khổng lồ",
        "nhỏ bé",
        "đáng sợ",
        "kinh khủng",
        "thần bí",
        "cổ xưa",
        "xa lạ",
        "quen thuộc",
        "bình tĩnh",
        "trầm trọng",
        "nồng đậm",
        "mãnh liệt",
        "nhẹ nhàng",
        "đặc biệt",
        "bình thường",
        "kỳ lạ",
        "lợi hại",
        "cường đại",
        "đen",
        "trắng",
        "đỏ",
        "xanh",
        "vàng",
        "tím",
    ])
});

const ZAI_TWO_CHAR_LOCS: &[(&str, &str)] = &[
    ("之中", "trong"),
    ("之内", "trong"),
    ("之外", "ngoài"),
    ("之上", "trên"),
    ("之下", "dưới"),
    ("之前", "trước"),
    ("之后", "sau"),
    ("里面", "trong"),
    ("外面", "ngoài"),
    ("上面", "trên"),
    ("下面", "dưới"),
    ("前面", "trước"),
    ("后面", "sau"),
    ("旁边", "bên cạnh"),
    ("周围", "xung quanh"),
    ("面前", "trước mặt"),
    ("背后", "sau lưng"),
    ("眼前", "trước mắt"),
    ("心中", "trong lòng"),
    ("手里", "trong tay"),
    ("手中", "trong tay"),
    ("眼里", "trong mắt"),
    ("眼中", "trong mắt"),
    ("身上", "trên người"),
    ("脸上", "trên mặt"),
    ("头顶", "trên đỉnh đầu"),
];

fn zai_one_char_loc(ch: char) -> Option<&'static str> {
    match ch {
        '里' => Some("trong"),
        '中' => Some("trong"),
        '上' => Some("trên"),
        '下' => Some("dưới"),
        '内' => Some("trong"),
        '外' => Some("ngoài"),
        '前' => Some("trước"),
        '后' => Some("sau"),
        '旁' => Some("bên cạnh"),
        _ => None,
    }
}

const BA_COMPLEMENTS: &[&str] = &[
    "起来", "下来", "出来", "进去", "回去", "过去", "上", "下", "开", "掉", "完", "住", "走", "好",
    "坏", "碎", "断", "死", "光",
];

fn is_ignored_particle(ch: char) -> bool {
    matches!(ch, '了' | '着' | '地' | '得')
}

pub fn convert_text(
    dict: &DictStore,
    input: &str,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    opts: &TranslateOptions,
    capitalize: bool,
    normalize_heading: bool,
) -> String {
    convert_text_inner(
        dict,
        input,
        story_names,
        global_names,
        opts,
        capitalize,
        normalize_heading,
        0,
    )
}

#[allow(clippy::too_many_arguments)]
fn convert_text_inner(
    dict: &DictStore,
    input: &str,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    opts: &TranslateOptions,
    capitalize: bool,
    normalize_heading: bool,
    grammar_depth: usize,
) -> String {
    if input.is_empty() {
        return String::new();
    }
    let simp_input = if grammar_depth == 0 {
        trad_to_simp(input)
    } else {
        std::borrow::Cow::Borrowed(input)
    };
    let text = if normalize_heading {
        normalize_chapter_heading(&simp_input)
    } else {
        simp_input.into_owned()
    };
    if cjk_stats(&text).0 == 0 {
        return if capitalize {
            normalize_punctuation(&text, normalize_heading)
        } else {
            text.trim().to_string()
        };
    }

    let max_story_len = max_char_len(story_names);
    let max_global_len = max_char_len(global_names);
    let chars: Vec<char> = text.chars().collect();

    let mut tokens: Vec<String> = Vec::new();
    let mut i = 0usize;
    while i < chars.len() {
        let ch = chars[i];
        if !is_cjk_char(ch) {
            let start = i;
            while i < chars.len() && !is_cjk_char(chars[i]) {
                i += 1;
            }
            tokens.push(chars[start..i].iter().collect());
            continue;
        }

        if opts.use_luat_nhan && dict.luat_nhan.rule_count > 0 {
            let ln_hit = dict.luat_nhan.match_anchored_at(&chars, i, |start| {
                match_any_entity(
                    dict,
                    &chars,
                    start,
                    story_names,
                    global_names,
                    max_story_len,
                    max_global_len,
                    opts.pronoun_profile,
                )
                .map(|m| m.1)
                .unwrap_or(0)
            });
            if let Some(hit) = ln_hit {
                let arg_raw: String = chars[hit.arg_start..hit.arg_end].iter().collect();
                let mut inner_opts = opts.clone();
                inner_opts.use_luat_nhan = false;
                let arg_out = convert_text_inner(
                    dict,
                    &arg_raw,
                    story_names,
                    global_names,
                    &inner_opts,
                    false,
                    false,
                    grammar_depth + 1,
                );
                tokens.push(hit.rule.render(&arg_out));
                i += hit.total_consumed;
                continue;
            }
        }

        if let Some((val, len)) = match_user_name(
            &chars,
            i,
            story_names,
            global_names,
            max_story_len,
            max_global_len,
        ) {
            if opts.use_luat_nhan
                && dict.luat_nhan.rule_count > 0
                && let Some((rule, consumed)) =
                    dict.luat_nhan.match_suffix_after_entity(&chars, i + len)
            {
                tokens.push(rule.render(&val));
                i += len + consumed;
                continue;
            }
            tokens.push(val);
            i += len;
            continue;
        }

        if opts.use_luat_nhan
            && grammar_depth < MAX_GRAMMAR_DEPTH
            && let Some((val, len)) = match_grammar(
                dict,
                &chars,
                i,
                story_names,
                global_names,
                max_story_len,
                max_global_len,
                opts,
                grammar_depth,
            )
        {
            tokens.push(val);
            i += len;
            continue;
        }

        let ent_hit = match_community_entity(dict, &chars, i, opts.pronoun_profile);
        let phrase_hit = match_phrase(dict, &chars, i, opts.pronoun_profile);
        if let Some((ent_val, ent_len)) = ent_hit
            && phrase_hit.as_ref().is_none_or(|p| ent_len >= p.1)
        {
            if opts.use_luat_nhan
                && dict.luat_nhan.rule_count > 0
                && let Some((rule, consumed)) = dict
                    .luat_nhan
                    .match_suffix_after_entity(&chars, i + ent_len)
            {
                tokens.push(rule.render(&ent_val));
                i += ent_len + consumed;
                continue;
            }
            tokens.push(ent_val);
            i += ent_len;
            continue;
        }

        if let Some((phrase_val, phrase_len)) = phrase_hit {
            tokens.push(phrase_val);
            i += phrase_len;
            continue;
        }

        if opts.filter_particles && is_ignored_particle(ch) {
            i += 1;
            continue;
        }

        let mut single_buf = [0u8; 4];
        let single = ch.encode_utf8(&mut single_buf);
        if let Some(single_val) = dict
            .viet_phrase
            .lookup(single)
            .or_else(|| dict.core.lookup(single))
        {
            if opts.invert_de && ch == '的' {
                tokens.push(DE_MARKER.to_string());
            } else if !single_val.is_empty() {
                tokens.push(single_val.to_string());
            }
            i += 1;
            continue;
        }

        if opts.invert_de && ch == '的' {
            tokens.push(DE_MARKER.to_string());
        } else {
            let hv = dict.phien_am.get(&ch).map(|s| s.as_str()).unwrap_or(single);
            tokens.push(hv.to_string());
        }
        i += 1;
    }

    let joined = join_tokens(tokens, opts.invert_de);
    if capitalize {
        normalize_punctuation(&joined, normalize_heading)
    } else {
        joined
    }
}

fn match_user_name(
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
) -> Option<(String, usize)> {
    let avail = chars.len() - pos;
    let max_len = max_story_len.max(max_global_len).min(avail);
    for len in (1..=max_len).rev() {
        let sub: String = chars[pos..pos + len].iter().collect();
        if len <= max_story_len
            && let Some(hit) = story_names.get(&sub)
        {
            return Some((hit.clone(), len));
        }
        if len <= max_global_len
            && let Some(hit) = global_names.get(&sub)
        {
            return Some((hit.clone(), len));
        }
    }
    None
}

fn match_community_entity(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    profile: PronounProfile,
) -> Option<(String, usize)> {
    let avail = chars.len() - pos;
    let first = chars[pos];
    let cn_max = dict.community_names.max_char_len_for_first(first);
    match profile {
        PronounProfile::Off => {
            let max_len = cn_max.min(avail);
            for len in (1..=max_len).rev() {
                let sub: String = chars[pos..pos + len].iter().collect();
                if let Some(hit) = dict.community_names.lookup(&sub) {
                    return Some((hit.to_string(), len));
                }
            }
            None
        }
        PronounProfile::Classic => {
            let pn_max = dict.pronouns.max_char_len_for_first(first);
            let max_len = cn_max.max(pn_max).min(avail);
            for len in (1..=max_len).rev() {
                let sub: String = chars[pos..pos + len].iter().collect();
                if len <= cn_max
                    && let Some(hit) = dict.community_names.lookup(&sub)
                {
                    return Some((hit.to_string(), len));
                }
                if len <= pn_max
                    && let Some(hit) = dict.pronouns.lookup(&sub)
                {
                    return Some((hit.to_string(), len));
                }
            }
            None
        }
        PronounProfile::Modern => {
            let mp_max = MODERN_PRONOUNS.max_char_len_for_first(first);
            let pn_max = dict.pronouns.max_char_len_for_first(first);
            let max_len = cn_max.max(pn_max).max(mp_max).min(avail);
            for len in (1..=max_len).rev() {
                let sub: String = chars[pos..pos + len].iter().collect();
                if len <= mp_max
                    && let Some(hit) = MODERN_PRONOUNS.lookup(&sub)
                {
                    return Some((hit.to_string(), len));
                }
                if len <= cn_max
                    && let Some(hit) = dict.community_names.lookup(&sub)
                {
                    return Some((hit.to_string(), len));
                }
                if len <= pn_max
                    && let Some(hit) = dict.pronouns.lookup(&sub)
                {
                    return Some((hit.to_string(), len));
                }
            }
            None
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn match_any_entity(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    profile: PronounProfile,
) -> Option<(String, usize)> {
    let u = match_user_name(
        chars,
        pos,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
    );
    let c = match_community_entity(dict, chars, pos, profile);
    match (u, c) {
        (Some(uv), Some(cv)) => {
            if uv.1 >= cv.1 {
                Some(uv)
            } else {
                Some(cv)
            }
        }
        (Some(uv), None) => Some(uv),
        (None, Some(cv)) => Some(cv),
        (None, None) => None,
    }
}

fn match_phrase(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    profile: PronounProfile,
) -> Option<(String, usize)> {
    let avail = chars.len() - pos;
    let first = chars[pos];
    let vp_max = dict.viet_phrase.max_char_len_for_first(first);
    let core_max = dict.core.max_char_len_for_first(first);
    let mv_max = if profile == PronounProfile::Modern {
        MODERN_VOCAB.max_char_len_for_first(first)
    } else {
        0
    };
    let max_len = vp_max.max(core_max).max(mv_max).min(avail);
    if max_len < 2 {
        return None;
    }
    for len in (2..=max_len).rev() {
        let sub: String = chars[pos..pos + len].iter().collect();
        if len <= mv_max
            && let Some(hit) = MODERN_VOCAB.lookup(&sub)
        {
            return Some((hit.to_string(), len));
        }
        if len <= vp_max
            && let Some(hit) = dict.viet_phrase.lookup(&sub)
        {
            return Some((hit.to_string(), len));
        }
        if len <= core_max
            && let Some(hit) = dict.core.lookup(&sub)
        {
            return Some((hit.to_string(), len));
        }
    }
    None
}

#[allow(clippy::too_many_arguments)]
fn match_grammar(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    opts: &TranslateOptions,
    grammar_depth: usize,
) -> Option<(String, usize)> {
    let sub_convert = |start: usize, end: usize| -> String {
        let slice: String = chars[start..end].iter().collect();
        convert_text_inner(
            dict,
            &slice,
            story_names,
            global_names,
            opts,
            false,
            false,
            grammar_depth + 1,
        )
    };

    if let Some(hit) = match_pair_conjunction(dict, chars, pos, opts, &sub_convert) {
        return Some(hit);
    }
    if let Some(hit) = match_chu_le(chars, pos, &sub_convert) {
        return Some(hit);
    }
    if let Some(hit) = match_de_shi_hou(dict, chars, pos, opts, &sub_convert) {
        return Some(hit);
    }
    if let Some(hit) = match_ba_sentence(
        dict,
        chars,
        pos,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts,
        &sub_convert,
    ) {
        return Some(hit);
    }
    if let Some(hit) = match_bi_comparison(
        dict,
        chars,
        pos,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts,
        &sub_convert,
    ) {
        return Some(hit);
    }
    if let Some(hit) = match_preposition_verb(
        dict,
        chars,
        pos,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts,
        &sub_convert,
    ) {
        return Some(hit);
    }
    match_zai_location(
        dict,
        chars,
        pos,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts,
        &sub_convert,
    )
}

fn match_pair_conjunction<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    const PAIRS: &[(&str, &str, &str, &str, usize)] = &[
        ("一边", "一边", "vừa ", " vừa ", 12),
        ("一面", "一面", "vừa ", " vừa ", 12),
        ("不仅", "而且", "không chỉ ", ", mà còn ", 12),
        ("不但", "而且", "không chỉ ", ", mà còn ", 12),
        ("虽然", "但是", "tuy ", ", nhưng ", 12),
        ("虽然", "但", "tuy ", ", nhưng ", 12),
        ("虽然", "却", "tuy ", ", nhưng lại ", 12),
        ("尽管", "但是", "dù ", ", nhưng ", 12),
        ("尽管", "但", "dù ", ", nhưng ", 12),
        ("尽管", "却", "dù ", ", nhưng lại ", 12),
        ("因为", "所以", "vì ", ", cho nên ", 12),
        ("既然", "那么", "đã ", ", thì ", 12),
        ("既然", "就", "đã ", ", thì ", 12),
        ("只要", "就", "chỉ cần ", ", thì ", 12),
        ("只有", "才", "chỉ có ", ", mới ", 12),
        ("无论", "都", "bất kể ", ", đều ", 12),
        ("不管", "都", "bất kể ", ", đều ", 12),
        ("不是", "而是", "không phải ", ", mà là ", 12),
        ("与其", "不如", "thà ", ", còn hơn ", 12),
        ("哪怕", "也", "cho dù ", ", cũng ", 12),
        ("就算", "也", "cho dù ", ", cũng ", 12),
        ("即使", "也", "cho dù ", ", cũng ", 12),
        ("如果", "就", "nếu ", ", thì ", 12),
        ("若是", "就", "nếu ", ", thì ", 12),
        ("一旦", "就", "một khi ", ", thì ", 12),
        ("连", "都", "ngay cả ", " cũng ", 8),
        ("连", "也", "ngay cả ", " cũng ", 8),
        ("从", "到", "từ ", " đến ", 8),
        ("越", "越", "càng ", " càng ", 4),
    ];

    for &(k1, k2, p1, p2, max_x) in PAIRS {
        let k1_chars: Vec<char> = k1.chars().collect();
        if !matches_chars(chars, pos, &k1_chars) {
            continue;
        }
        if k1_chars.len() == 1 && match_phrase(dict, chars, pos, opts.pronoun_profile).is_some() {
            continue;
        }
        let x_start = pos + k1_chars.len();
        let k2_chars: Vec<char> = k2.chars().collect();
        let scan_max = (x_start + max_x + 2).min(chars.len());
        if scan_max < k2_chars.len() {
            continue;
        }
        for j in (x_start + 1)..=(scan_max - k2_chars.len()) {
            let prev = chars[j - 1];
            if is_sentence_stop_char(prev) {
                break;
            }
            if !matches_chars(chars, j, &k2_chars) {
                continue;
            }
            let mut x_end = j;
            if x_end > x_start && matches!(chars[x_end - 1], '，' | ',') {
                x_end -= 1;
            }
            let x_len = x_end - x_start;
            if x_len < 1 || x_len > max_x {
                continue;
            }
            let y_start = j + k2_chars.len();
            let mut y_end = y_start;
            let y_limit = (y_start + 12).min(chars.len());
            while y_end < y_limit && !is_clause_stop_char(chars[y_end]) {
                y_end += 1;
            }
            if y_end <= y_start {
                continue;
            }
            if y_end < chars.len()
                && !is_clause_stop_char(chars[y_end])
                && is_cjk_char(chars[y_end])
            {
                continue;
            }
            let x_out = sub_convert(x_start, x_end);
            let y_out = sub_convert(y_start, y_end);
            return Some((format!("{p1}{x_out}{p2}{y_out}"), y_end - pos));
        }
    }
    None
}

fn match_chu_le<F>(chars: &[char], pos: usize, sub_convert: &F) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    if !matches_chars(chars, pos, &['除', '了']) {
        return None;
    }
    let x_start = pos + 2;
    if chars.len() < 2 {
        return None;
    }
    let limit = chars.len() - 2;
    if x_start + 1 > limit {
        return None;
    }
    let max_end = (x_start + 10).min(limit);
    for k in (x_start + 1)..=max_end {
        let prev = chars[k - 1];
        if !is_cjk_char(prev) || is_clause_stop_char(prev) {
            break;
        }
        if matches_chars(chars, k, &['之', '外']) || matches_chars(chars, k, &['以', '外']) {
            let inner = sub_convert(x_start, k).trim().to_string();
            if inner.is_empty() {
                return None;
            }
            return Some((format!("ngoài {inner} ra"), k + 2 - pos));
        }
    }
    None
}

fn match_de_shi_hou<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    if chars[pos] == '的' {
        return None;
    }
    let mut inner_start = pos;
    if chars[pos] == '在' && match_phrase(dict, chars, pos, opts.pronoun_profile).is_none() {
        inner_start = pos + 1;
    }
    if chars.len() < 3 {
        return None;
    }
    let limit = chars.len() - 3;
    if inner_start + 1 > limit {
        return None;
    }
    let max_de = (inner_start + 8).min(limit);
    for de_pos in (inner_start + 1)..=max_de {
        let prev = chars[de_pos - 1];
        if !is_cjk_char(prev) || is_clause_stop_char(prev) {
            break;
        }
        if matches_chars(chars, de_pos, &['的', '时', '候']) {
            let inner = sub_convert(inner_start, de_pos).trim().to_string();
            if inner.is_empty() {
                return None;
            }
            return Some((format!("khi {inner}"), de_pos + 3 - pos));
        }
    }
    None
}

#[allow(clippy::too_many_arguments)]
fn match_zai_location<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    if chars[pos] != '在' || match_phrase(dict, chars, pos, opts.pronoun_profile).is_some() {
        return None;
    }
    let x_start = pos + 1;
    if chars.is_empty() {
        return None;
    }
    let limit = chars.len() - 1;
    if x_start + 1 > limit || !is_cjk_char(chars[x_start]) {
        return None;
    }
    let mut de_count = 0usize;
    let max_k = (x_start + 7).min(limit);
    for k in (x_start + 1)..=max_k {
        let prev = chars[k - 1];
        if !is_cjk_char(prev) || is_clause_stop_char(prev) {
            break;
        }
        if prev == '的' {
            de_count += 1;
            if de_count > 1 {
                break;
            }
            continue;
        }

        let mut loc_vi: Option<&str> = None;
        let mut loc_len = 0usize;
        for &(cn, vi) in ZAI_TWO_CHAR_LOCS {
            let pat: Vec<char> = cn.chars().collect();
            if matches_chars(chars, k, &pat) {
                if let Some((_, p_len)) = match_phrase(dict, chars, k, opts.pronoun_profile)
                    && p_len > 2
                {
                    continue;
                }
                loc_vi = Some(vi);
                loc_len = 2;
                break;
            }
        }
        if loc_vi.is_none()
            && let Some(one) = zai_one_char_loc(chars[k])
            && match_phrase(dict, chars, k, opts.pronoun_profile).is_none()
            && match_any_entity(
                dict,
                chars,
                k,
                story_names,
                global_names,
                max_story_len,
                max_global_len,
                opts.pronoun_profile,
            )
            .is_none()
        {
            loc_vi = Some(one);
            loc_len = 1;
        }
        if let Some(vi) = loc_vi {
            let x_out = sub_convert(x_start, k).trim().to_string();
            if x_out.is_empty() {
                return None;
            }
            return Some((format!("{vi} {x_out}"), k + loc_len - pos));
        }
    }
    None
}

#[allow(clippy::too_many_arguments)]
fn match_ba_sentence<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    if chars[pos] != '把' && chars[pos] != '将' {
        return None;
    }
    if match_phrase(dict, chars, pos, opts.pronoun_profile).is_some() {
        return None;
    }
    let o_start = pos + 1;
    if o_start >= chars.len() || !is_cjk_char(chars[o_start]) {
        return None;
    }

    let obj_unit_len = |p: usize| -> usize {
        if p >= chars.len() || !is_cjk_char(chars[p]) {
            return 0;
        }
        let u = match_user_name(
            chars,
            p,
            story_names,
            global_names,
            max_story_len,
            max_global_len,
        )
        .map(|m| m.1)
        .unwrap_or(0);
        let c = match_community_entity(dict, chars, p, opts.pronoun_profile)
            .map(|m| m.1)
            .unwrap_or(0);
        let ph = match_phrase(dict, chars, p, opts.pronoun_profile)
            .map(|m| m.1)
            .unwrap_or(0);
        u.max(c).max(ph).max(1)
    };

    let u1 = obj_unit_len(o_start);
    let mut o_end = o_start + u1;
    for _ in 0..2 {
        if o_end + 1 < chars.len() && chars[o_end] == '的' && is_cjk_char(chars[o_end + 1]) {
            let next_unit = obj_unit_len(o_end + 1);
            if (o_end + 1 + next_unit) - o_start <= 10 {
                o_end = o_end + 1 + next_unit;
                continue;
            }
        }
        break;
    }
    if o_end - o_start > 10 || o_end >= chars.len() {
        return None;
    }

    let v_start = o_end;
    if !is_cjk_char(chars[v_start]) {
        return None;
    }
    let phrase_v = match_phrase(dict, chars, v_start, opts.pronoun_profile);
    let ent_v = match_any_entity(
        dict,
        chars,
        v_start,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts.pronoun_profile,
    );
    let valid_phrase_v = phrase_v
        .as_ref()
        .is_some_and(|pv| ent_v.as_ref().is_none_or(|ev| pv.1 > ev.1));

    let mut comp_total_len: Option<usize> = None;
    let mut matched_comp: Option<&str> = None;
    if v_start + 1 < chars.len() {
        for &comp in BA_COMPLEMENTS {
            let comp_chars: Vec<char> = comp.chars().collect();
            if matches_chars(chars, v_start + 1, &comp_chars) {
                comp_total_len = Some(1 + comp_chars.len());
                matched_comp = Some(comp);
                break;
            }
        }
    }

    if let Some(comp_len) = comp_total_len
        && (!valid_phrase_v || phrase_v.as_ref().is_none_or(|pv| comp_len > pv.1))
    {
        let verb_out = sub_convert(v_start, v_start + 1);
        let comp_raw = matched_comp?;
        let comp_out = dict
            .viet_phrase
            .lookup(comp_raw)
            .or_else(|| dict.core.lookup(comp_raw))
            .map(str::to_string)
            .unwrap_or_else(|| sub_convert(v_start + 1, v_start + comp_len));
        let mut v_end = v_start + comp_len;
        if opts.filter_particles && v_end < chars.len() && chars[v_end] == '了' {
            v_end += 1;
        }
        let o_out = sub_convert(o_start, o_end);
        let v_out = if comp_out.is_empty() {
            verb_out
        } else {
            format!("{verb_out} {comp_out}")
        };
        return Some((format!("{v_out} {o_out}"), v_end - pos));
    }

    if valid_phrase_v && let Some((_, pv_len)) = phrase_v {
        let mut v_end = v_start + pv_len;
        if opts.filter_particles && v_end < chars.len() && chars[v_end] == '了' {
            v_end += 1;
        }
        let o_out = sub_convert(o_start, o_end);
        let v_out = sub_convert(v_start, v_start + pv_len);
        return Some((format!("{v_out} {o_out}"), v_end - pos));
    }

    None
}

#[allow(clippy::too_many_arguments)]
fn match_bi_comparison<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    if chars[pos] != '比' || match_phrase(dict, chars, pos, opts.pronoun_profile).is_some() {
        return None;
    }
    let x_start = pos + 1;
    if x_start >= chars.len() || !is_cjk_char(chars[x_start]) {
        return None;
    }
    let ent_x = match_any_entity(
        dict,
        chars,
        x_start,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts.pronoun_profile,
    );
    let phr_x = match_phrase(dict, chars, x_start, opts.pronoun_profile);
    let x_len = match (ent_x, phr_x) {
        (Some(e), Some(p)) if e.1 >= p.1 => e.1,
        (Some(e), None) => e.1,
        (_, Some(p)) => p.1,
        (None, None) => 0,
    };
    if !(1..=5).contains(&x_len) {
        return None;
    }

    let mut cur = x_start + x_len;
    if cur >= chars.len() || !is_cjk_char(chars[cur]) {
        return None;
    }

    let mut deg_prefix = "";
    const DEG_RULES: &[(&str, &str)] = &[
        ("更加", "càng "),
        ("还要", "còn "),
        ("更", "càng "),
        ("还", "còn "),
    ];
    for &(cn, vi) in DEG_RULES {
        let pat: Vec<char> = cn.chars().collect();
        if matches_chars(chars, cur, &pat) {
            deg_prefix = vi;
            cur += pat.len();
            break;
        }
    }
    if cur >= chars.len() || !is_cjk_char(chars[cur]) {
        return None;
    }

    let adj_end = if let Some((_, adj_len)) = match_phrase(dict, chars, cur, opts.pronoun_profile)
        && (2..=4).contains(&adj_len)
    {
        cur + adj_len
    } else {
        let after_single = cur + 1;
        let is_much_next = matches_chars(chars, after_single, &['得', '多'])
            || matches_chars(chars, after_single, &['多', '了']);
        let is_boundary_next =
            after_single >= chars.len() || is_clause_stop_char(chars[after_single]);
        if !is_much_next && !is_boundary_next {
            return None;
        }
        after_single
    };

    let mut total_end = adj_end;
    let mut much_suffix = "";
    if matches_chars(chars, adj_end, &['得', '多']) || matches_chars(chars, adj_end, &['多', '了'])
    {
        total_end = adj_end + 2;
        much_suffix = " nhiều";
    }

    let x_out = sub_convert(x_start, x_start + x_len);
    let adj_out = sub_convert(cur, adj_end);
    Some((
        format!("{deg_prefix}{adj_out} hơn {x_out}{much_suffix}"),
        total_end - pos,
    ))
}

#[allow(clippy::too_many_arguments)]
fn match_preposition_verb<F>(
    dict: &DictStore,
    chars: &[char],
    pos: usize,
    story_names: &HashMap<String, String>,
    global_names: &HashMap<String, String>,
    max_story_len: usize,
    max_global_len: usize,
    opts: &TranslateOptions,
    sub_convert: &F,
) -> Option<(String, usize)>
where
    F: Fn(usize, usize) -> String,
{
    let prep = match chars[pos] {
        '对' => "với",
        '向' | '朝' => "về phía",
        _ => return None,
    };
    if match_phrase(dict, chars, pos, opts.pronoun_profile).is_some() {
        return None;
    }
    let o_start = pos + 1;
    if o_start >= chars.len() || !is_cjk_char(chars[o_start]) {
        return None;
    }
    let ent_o = match_any_entity(
        dict,
        chars,
        o_start,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts.pronoun_profile,
    );
    let phr_o = match_phrase(dict, chars, o_start, opts.pronoun_profile);
    let o_len = match (ent_o, phr_o) {
        (Some(e), Some(p)) if e.1 >= p.1 => e.1,
        (Some(e), None) => e.1,
        (_, Some(p)) => p.1,
        (None, None) => return None,
    };
    if !(1..=5).contains(&o_len) {
        return None;
    }
    let v_start = o_start + o_len;
    if v_start >= chars.len() || !is_cjk_char(chars[v_start]) {
        return None;
    }
    let (_, v_len) = match_phrase(dict, chars, v_start, opts.pronoun_profile)?;
    if !(2..=4).contains(&v_len) {
        return None;
    }
    let ent_v = match_any_entity(
        dict,
        chars,
        v_start,
        story_names,
        global_names,
        max_story_len,
        max_global_len,
        opts.pronoun_profile,
    );
    if ent_v.is_some_and(|e| e.1 >= v_len) {
        return None;
    }

    let mut v_end = v_start + v_len;
    if opts.filter_particles && v_end < chars.len() && matches!(chars[v_end], '了' | '着') {
        v_end += 1;
    }
    let o_out = sub_convert(o_start, o_start + o_len).trim().to_string();
    let v_out = sub_convert(v_start, v_start + v_len).trim().to_string();
    if o_out.is_empty() || v_out.is_empty() {
        return None;
    }
    Some((format!("{v_out} {prep} {o_out}"), v_end - pos))
}

fn join_tokens(tokens: Vec<String>, invert_de: bool) -> String {
    let mut work = tokens;
    if invert_de {
        let mut i = 0usize;
        while i < work.len() {
            if work[i] != DE_MARKER {
                i += 1;
                continue;
            }
            let left = find_phrase_range_left(&work, i);
            let right = find_phrase_range_right(&work, i);
            if let (Some((ls, le)), Some((rs, re))) = (left, right) {
                let a = render_range(&work, ls, le);
                let b = render_range(&work, rs, re);
                let a_lower = a.trim_start().to_lowercase();
                let is_modifier_adj = DE_LEFT_MODIFIERS.iter().any(|&m| {
                    a_lower == m
                        || a_lower.starts_with(&format!("{m} "))
                        || a_lower.ends_with(&format!(" {m}"))
                });
                let replacement = if is_modifier_adj {
                    format!("{b} {a}")
                } else {
                    format!("{b} của {a}")
                };
                work.splice(ls..=re, [replacement]);
                i = ls + 1;
            } else {
                work[i] = if right.is_none() {
                    String::new()
                } else {
                    "của".to_string()
                };
                i += 1;
            }
        }
    }

    let mut out = String::new();
    for tok in work {
        let t = if tok == DE_MARKER {
            "của"
        } else {
            tok.as_str()
        };
        if t.is_empty() {
            continue;
        }
        if out.is_empty() {
            out.push_str(t);
            continue;
        }
        let last_ch = out.chars().next_back().unwrap_or(' ');
        let first_ch = t.chars().next().unwrap_or(' ');
        if !is_punct_or_space(last_ch) && !is_punct_or_space(first_ch) {
            out.push(' ');
        }
        out.push_str(t);
    }
    dedup_function_words(&out)
}

fn dedup_function_words(input: &str) -> String {
    let words: Vec<&str> = input.split(' ').collect();
    if words.len() < 2 {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut prev_lower = String::new();
    for (idx, &w) in words.iter().enumerate() {
        let lower = w.to_lowercase();
        if idx > 0
            && !w.is_empty()
            && matches!(lower.as_str(), "của" | "đã" | "là" | "rất" | "không")
            && lower == prev_lower
        {
            continue;
        }
        if !out.is_empty() {
            out.push(' ');
        }
        out.push_str(w);
        prev_lower = lower;
    }
    out
}

fn find_phrase_range_left(work: &[String], de_idx: usize) -> Option<(usize, usize)> {
    if de_idx == 0 {
        return None;
    }
    let mut end = de_idx - 1;
    while work[end].trim().is_empty() {
        if end == 0 {
            return None;
        }
        end -= 1;
    }
    if has_boundary(&work[end]) {
        return None;
    }
    let mut start = end;
    for _ in 0..2 {
        if start == 0 {
            break;
        }
        let mut prev = start - 1;
        let mut found_prev = true;
        while work[prev].trim().is_empty() {
            if prev == 0 {
                found_prev = false;
                break;
            }
            prev -= 1;
        }
        if found_prev
            && !has_boundary(&work[prev])
            && DE_LEFT_MODIFIERS.contains(work[prev].trim().to_lowercase().as_str())
        {
            start = prev;
        } else {
            break;
        }
    }
    Some((start, end))
}

fn find_phrase_range_right(work: &[String], de_idx: usize) -> Option<(usize, usize)> {
    let mut start = de_idx + 1;
    while start < work.len() && work[start].trim().is_empty() {
        start += 1;
    }
    if start >= work.len() || has_boundary(&work[start]) {
        return None;
    }
    Some((start, start))
}

fn has_boundary(tok: &str) -> bool {
    if tok == DE_MARKER {
        return true;
    }
    tok.chars().any(|c| {
        matches!(
            c,
            '。' | '，'
                | '、'
                | '！'
                | '？'
                | '：'
                | '；'
                | '“'
                | '”'
                | '‘'
                | '’'
                | '（'
                | '）'
                | '【'
                | '】'
                | '《'
                | '》'
                | '.'
                | ','
                | '!'
                | '?'
                | ';'
                | ':'
                | '\n'
                | '\r'
                | '"'
        )
    })
}

fn render_range(work: &[String], start: usize, end: usize) -> String {
    let mut parts = Vec::new();
    for item in &work[start..=end] {
        let t = item.trim();
        if !t.is_empty() {
            parts.push(t);
        }
    }
    parts.join(" ")
}

fn is_punct_or_space(ch: char) -> bool {
    matches!(ch, ' ' | '\n' | '\r' | ',' | '.' | '!' | '?' | ':' | ';')
}

fn matches_chars(chars: &[char], pos: usize, pat: &[char]) -> bool {
    if pos + pat.len() > chars.len() {
        return false;
    }
    chars[pos..pos + pat.len()] == *pat
}

fn is_sentence_stop_char(c: char) -> bool {
    matches!(
        c,
        '。' | '！' | '？' | '；' | '\n' | '\r' | '.' | '!' | '?' | ';'
    )
}

fn is_clause_stop_char(c: char) -> bool {
    is_sentence_stop_char(c)
        || matches!(
            c,
            '，' | '、'
                | '：'
                | ','
                | ':'
                | '”'
                | '’'
                | '）'
                | '】'
                | '》'
                | '」'
                | '』'
                | '"'
                | ')'
                | ']'
        )
}

fn max_char_len(names: &HashMap<String, String>) -> usize {
    names
        .keys()
        .map(|k| k.chars().count())
        .max()
        .unwrap_or(0)
        .min(FALLBACK_MAX_NAME_LEN)
}
