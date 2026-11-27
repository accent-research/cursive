#!/bin/sh
# Conversational test text for `cursive_train.conversation_eval` (2026-11-26), pinned by SHA-256, into
# training/data/conversational/. Evaluation only: never trained on, never in the app.
#   - Enron Mobile Email Dataset (Vertanen & Kristensson 2011; no license stated; user OK for evaluation)
#   - Taskmaster-1 self-dialogs (Google, CC BY 4.0)
#   - optional: Vertanen & Kristensson's mobile-text 64K-word 3-gram, small (CC BY 4.0). Its host
#     refuses scripted downloads: download it in a browser from
#     https://digitalcommons.mtu.edu/mobiletext/2/ ("64k words, 3-gram, small", 39.9 MB) into the folder
#     and this script checks it.
# Tatoeba (the third set) comes with the n-gram data (`ngrams.py`, `count-tatoeba`).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/data/conversational"
mkdir -p "$OUT"
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

fetch() { # hash file url
	dest="$OUT/$2"
	if [ -f "$dest" ] && [ "$(sha "$dest")" = "$1" ]; then
		echo "ok       $2"
		return
	fi
	echo "fetching $2"
	curl -fL --retry 4 -o "$dest.part" "$3"
	got=$(sha "$dest.part")
	if [ "$got" != "$1" ]; then
		echo "SHA-256 mismatch for $2: expected $1, got $got" >&2
		rm -f "$dest.part"
		exit 1
	fi
	mv "$dest.part" "$dest"
}

fetch bedd81e7002ee2d9b033ce1d31bbce79a6e3258a6a1c2557a8f7e0910922d72e enronmobile.zip \
	https://keithv.com/software/enronmobile/enronmobile.zip
fetch 1e590ed0ccee279e40c2fb9e083d3b9417477c6bfe35ce5b2277167698dd858d taskmaster1-self-dialogs.json \
	https://raw.githubusercontent.com/google-research-datasets/Taskmaster/master/TM-1-2019/self-dialogs.json
(cd "$OUT" && unzip -o -q enronmobile.zip -x 'enronmobile/build/*')
echo "ok       enronmobile/ (unpacked)"
LM="$OUT/lm_mobile_word_3gram_small.arpa.gz"
if [ -f "$LM" ]; then
	[ "$(sha "$LM")" = 4987c34727c21285fab770f9352af42413d46276817e9dbbda17b2715d197da6 ] || { echo "SHA-256 mismatch for $LM" >&2; exit 1; }
	echo "ok       lm_mobile_word_3gram_small.arpa.gz"
else
	echo "optional lm_mobile_word_3gram_small.arpa.gz missing (download it in a browser; see above)"
fi
