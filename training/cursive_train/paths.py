"""Where things live. Everything under data/ and runs/ is gitignored."""

from pathlib import Path

TRAINING_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = TRAINING_DIR / "data"
DATASET_DIR = DATA_DIR / "swipe.futo.org"
CACHE_DIR = DATA_DIR / "cache"
RUNS_DIR = TRAINING_DIR / "runs"
CONFIG_DIR = TRAINING_DIR / "configs"
