"""Self-describing morphological/casing/numeric `<unk-*>` buckets for `ContextLM` & `CVOC` v1.

Mirrors `CursiveKeyboardKit/Lexicon/ContextVocab+MorphRules.swift` bit-for-bit so non-English
agglutinative language packs can declare ordered suffix, casing, and number fallback rules inside
their `.cvoc` special-token slots (indices `3 ..< firstWordIndex`) without altering the `CVOC`
binary header or requiring per-language hard-coded Swift tables.
"""

from __future__ import annotations

from collections.abc import Callable
import unicodedata

from .lm_data import classify_unk
from .lm_model import MORPH_SPECIALS, UNKNOWN

SPECIALS_3 = ["<pad>", "<s>", "<unk>"]
ENGLISH_MORPH_SPECIALS = list(MORPH_SPECIALS)
ENGLISH_REGIONAL_LANGS = {"en-GB", "en-CA", "en-AU"}
MAX_SPECIAL_TOKENS = 32

AGGLUTINATIVE_PRIORITY: list[str] = [
    "az", "tr", "fi", "hu", "ko", "et", "eu", "ka", "uz", "kk", "ky", "mn",
]

AGGLUTINATIVE_MORPH_RULES: dict[str, list[str]] = {
    "tr": [
        "<unk-num>",
        "<unk-suf-tr:4:lar|ler|ları|leri>",
        "<unk-suf-tr:5:dan|den|tan|ten>",
        "<unk-suf-tr:4:da|de|ta|te|nda|nde>",
        "<unk-suf-tr:4:nın|nin|nun|nün|ın|in|un|ün>",
        "<unk-suf-tr:5:yor|mak|mek|mış|miş|muş|müş|acak|ecek|dık|dik>",
        "<unk-suf-tr:4:dı|di|du|dü|tı|ti|tu|tü|sa|se|an|en>",
        "<unk-suf-tr:4:la|le|lı|li|lu|lü|sız|siz|ya|ye|na|ne>",
        "<unk-cap>",
    ],
    "az": [
        "<unk-num>",
        "<unk-suf-tr:4:lar|lər|ları|ləri>",
        "<unk-suf-tr:5:dan|dən>",
        "<unk-suf-tr:4:da|də|nda|ndə>",
        "<unk-suf-tr:4:nın|nin|nun|nün|ın|in|un|ün>",
        "<unk-suf-tr:5:maq|mək|mış|miş|muş|müş|acaq|əcək|ır|ir|ur|ür>",
        "<unk-suf-tr:4:dı|di|du|dü|sa|sə|an|ən|ar|ər>",
        "<unk-suf-tr:4:la|lə|lı|li|lu|lü|ya|yə|na|nə>",
        "<unk-cap>",
    ],
    "uz": [
        "<unk-num>",
        "<unk-suf:4:lar|lari|larni>",
        "<unk-suf:4:ning|ni|ng>",
        "<unk-suf:5:dan|dagi>",
        "<unk-suf:4:da|ga|ka|qa>",
        "<unk-suf:5:gan|otgan|moq|ish|adi|ydi|ing>",
        "<unk-suf:4:di|sa|ib|li|siz|ma|an>",
        "<unk-cap>",
    ],
    "kk": [
        "<unk-num>",
        "<unk-suf:4:лар|лер|дар|дер|тар|тер>",
        "<unk-suf:4:ның|нің|дың|дің|тың|тің|ың|ің|ын|ін>",
        "<unk-suf:5:дан|ден|тан|тен|нан|нен>",
        "<unk-suf:4:да|де|та|те|ға|ге|қа|ке>",
        "<unk-suf:4:мен|бен|пен|ды|ді|ты|ті|ны|ні>",
        "<unk-suf:5:ған|ген|қан|кен|ады|еді|йды|йді|ан|ен>",
        "<unk-cap>",
    ],
    "ky": [
        "<unk-num>",
        "<unk-suf:4:лар|лер|лор|лөр|дар|дер|тар|тер|ар|ер|әр>",
        "<unk-suf:4:нын|нин|нун|нүн|ның|нің|дың|дің|тын|тин|ың|ің>",
        "<unk-suf:5:дан|ден|дон|дөн|тан|тен|тон|төн|лән>",
        "<unk-suf:4:да|де|до|дө|та|те|га|ге|го|гө|ка|ке|нда|нде>",
        "<unk-suf:4:ган|ген|гон|гөн|гән|кан|кен|ат|ет|ды|ди|ду|дү|ан|ен|ән>",
        "<unk-suf:4:ны|ни|ну|нү|бы|би|нә>",
        "<unk-cap>",
    ],
    "fi": [
        "<unk-num>",
        "<unk-suf:5:ssa|ssä|sta|stä|lla|llä|lta|ltä|lle|ksi|tta|ttä>",
        "<unk-suf:5:seen|siin|ihin|eihin|aan|ään>",
        "<unk-suf:5:nen|sen|set|sten|inen>",
        "<unk-suf:5:vat|vät|isi|nut|nyt|neet|tiin|taan|tään>",
        "<unk-suf:4:na|nä|ta|tä>",
        "<unk-suf:4:en|in|an|än|on|ön>",
        "<unk-cap>",
    ],
    "et": [
        "<unk-num>",
        "<unk-suf:4:sse|st|le|lt|ga|ks|ta|ni|na>",
        "<unk-suf:4:te|de|id|sid|sed|test|dest>",
        "<unk-suf:5:mine|mise|tud|nud|vad|des>",
        "<unk-suf:4:ne|se|us|use|ine>",
        "<unk-cap>",
    ],
    "hu": [
        "<unk-num>",
        "<unk-suf:5:ban|ben|ból|ből|ról|ről|tól|től|hoz|hez|höz|nak|nek|val|vel>",
        "<unk-suf:4:ba|be|ra|re|on|en|ön|ig|ért|ként|an|al|el>",
        "<unk-suf:4:ok|ek|ök|ak|okat|eket>",
        "<unk-suf:5:ott|ett|ött|ni|ás|és|ság|ség>",
        "<unk-suf:4:at|et|ot|öt|t>",
        "<unk-cap>",
    ],
    "ko": [
        "<unk-num>",
        "<unk-suf:3:에서|에게|으로|부터|까지|처럼|보다|마다>",
        "<unk-suf:2:은|는|이|가|을|를|의|에|로|도|만|와|과>",
        "<unk-suf:3:니다|습니|입니|합니|됩니|였습|았습|었습>",
        "<unk-suf:2:다|요|죠|네|군|자|지>",
        "<unk-suf:2:고|서|면|며|지만|는데|니까|아서|어서>",
        "<unk-suf:2:한|하는|된|되는|할|될|인|적인|기>",
        "<unk-suf:2:들|들이|들은|들을|들의>",
    ],
    "eu": [
        "<unk-num>",
        "<unk-suf:4:ren|aren|en|ko|eko|ako>",
        "<unk-suf:4:tik|etik|ra|era|an|ean|tan|etan|kin|ekin>",
        "<unk-suf:4:ak|ek|ik|ari|ei|ia|na>",
        "<unk-suf:5:tzen|ten|tu|du|go|tze>",
        "<unk-cap>",
    ],
    "ka": [
        "<unk-num>",
        "<unk-suf:4:ის|სთვის|იდან|ამდე>",
        "<unk-suf:4:ში|ზე|ით|ად|თან>",
        "<unk-suf:4:ები|ებს|ების|ებმა|ებით>",
        "<unk-suf:4:მა|ს>",
        "<unk-suf:5:ება|ობს|ავს|ული|ებული|ებაა|ია|ან>",
        "<unk-suf:4:ი|ა>",
    ],
    "mn": [
        "<unk-num>",
        "<unk-suf:4:ийн|ын|ний|ны|йн>",
        "<unk-suf:4:ийг|ыг>",
        "<unk-suf:4:аас|ээс|оос|өөс|аар|ээр|оор|өөр|ар|эр>",
        "<unk-suf:4:тай|тэй|той|гүй|аа|ээ|оо|өө>",
        "<unk-suf:5:ууд|үүд|чууд|чүүд>",
        "<unk-suf:4:сан|сэн|сон|сөн|даг|дэг|дог|дөг|ан|эн>",
        "<unk-cap>",
    ],
}


def is_morph_special(token: str) -> bool:
    return token.startswith("<unk-") and token.endswith(">")


def count_specials(words: list[str]) -> int:
    if len(words) < 3:
        return min(len(words), 3)
    end = 3
    limit = min(len(words), MAX_SPECIAL_TOKENS)
    while end < limit and is_morph_special(words[end]):
        end += 1
    return end


def specials_for_lang(lang: str) -> list[str]:
    if lang in ENGLISH_REGIONAL_LANGS:
        return list(ENGLISH_MORPH_SPECIALS)
    rules = AGGLUTINATIVE_MORPH_RULES.get(lang)
    if rules:
        return SPECIALS_3 + list(rules)
    return list(SPECIALS_3)


def _fold_turkic(norm: str) -> str:
    return unicodedata.normalize("NFC", norm.replace("İ", "i").replace("I", "ı").lower())


def _fold_lower(norm: str) -> str:
    return unicodedata.normalize("NFC", norm.lower())


def _is_unicode_number(norm: str) -> bool:
    return any(unicodedata.category(ch).startswith("N") for ch in norm)


def _is_capitalized(norm: str, is_sentence_start: bool) -> bool:
    if not norm:
        return False
    if not is_sentence_start and unicodedata.category(norm[0]) in ("Lu", "Lt"):
        return True
    return len(norm) >= 2 and all(unicodedata.category(ch) == "Lu" for ch in norm)


def _parse_rule(token: str, slot_id: int) -> tuple | None:
    if token == "<unk-num>":
        return ("num", slot_id)
    if token == "<unk-cap>":
        return ("cap", slot_id)
    if not is_morph_special(token):
        return None
    parts = token[1:-1].split(":", 2)
    if len(parts) != 3:
        return None
    kind, min_len_raw, suffixes_raw = parts
    try:
        min_len = int(min_len_raw)
    except ValueError:
        return None
    if min_len < 1 or kind not in ("unk-suf", "unk-suf-tr"):
        return None
    suffixes = tuple(unicodedata.normalize("NFC", s) for s in suffixes_raw.split("|") if s)
    if not suffixes:
        return None
    return ("suf", slot_id, kind == "unk-suf-tr", min_len, suffixes)


def compile_morph_classifier(specials: list[str]) -> Callable[[str, bool], int]:
    """Returns a fast `(raw_word, is_sentence_start) -> bucket_id` callable for `specials`."""
    n_spec = count_specials(specials)
    if n_spec <= 3:
        return lambda _raw, _is_start=False: UNKNOWN
    if n_spec == len(ENGLISH_MORPH_SPECIALS) and specials[:n_spec] == ENGLISH_MORPH_SPECIALS:
        return classify_unk

    rules = tuple(
        parsed
        for slot_id in range(3, n_spec)
        if (parsed := _parse_rule(specials[slot_id], slot_id)) is not None
    )
    if not rules:
        return lambda _raw, _is_start=False: UNKNOWN

    def classify(raw_word: str, is_sentence_start: bool = False) -> int:
        norm = unicodedata.normalize("NFC", raw_word.replace("’", "'").replace("‘", "'"))
        lower_folded: str | None = None
        turkic_folded: str | None = None
        for rule in rules:
            kind = rule[0]
            if kind == "num":
                if _is_unicode_number(norm):
                    return rule[1]
            elif kind == "cap":
                if _is_capitalized(norm, is_sentence_start):
                    return rule[1]
            else:
                _, slot_id, turkic, min_len, suffixes = rule
                if turkic:
                    if turkic_folded is None:
                        turkic_folded = _fold_turkic(norm)
                    folded = turkic_folded
                else:
                    if lower_folded is None:
                        lower_folded = _fold_lower(norm)
                    folded = lower_folded
                if len(folded) >= min_len and folded.endswith(suffixes):
                    return slot_id
        return UNKNOWN

    return classify


def classify_vocab_unk(raw_word: str, specials: list[str], is_sentence_start: bool = False) -> int:
    return compile_morph_classifier(specials)(raw_word, is_sentence_start)
