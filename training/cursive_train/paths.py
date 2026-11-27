"""Where things live. Everything under data/ and runs/ is gitignored."""

from pathlib import Path

TRAINING_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = TRAINING_DIR / "data"
DATASET_DIR = DATA_DIR / "swipe.futo.org"
CACHE_DIR = DATA_DIR / "cache"
RUNS_DIR = TRAINING_DIR / "runs"
CONFIG_DIR = TRAINING_DIR / "configs"


def portable(path: Path) -> str:
    """A path for metadata that leaves the machine (exported models): relative to training/, never
    absolute, since an absolute path names the user and their folders (2026-11-27)."""
    path = Path(path).resolve()
    try:
        return str(path.relative_to(TRAINING_DIR))
    except ValueError:
        return path.name
