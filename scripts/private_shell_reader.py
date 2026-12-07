"""Generate the fixed catalog's bounded Shell reader; never connects to a device."""
from pathlib import Path
import shlex

from private_dynamic_profiles import get_profile, profile_digest

SOURCES = Path(__file__).parent / 'device_collection_sources'
SCAN_LIMIT = 160 * 1024 * 1024


def build_script(profile_id):
    profile = get_profile(profile_id)
    values = {
        '@PROFILE@': shlex.quote(profile_id),
        '@DIGEST@': shlex.quote(profile_digest(profile)),
        '@FILETYPE@': str(profile['fileType']),
        '@SCAN_LIMIT@': str(SCAN_LIMIT),
        '@OWNERS@': shlex.quote('|'.join(dict.fromkeys(m['owner'] for m in profile['methods']))),
        '@SELECTORS@': shlex.quote('|'.join(dict.fromkeys(m['selector'] for m in profile['methods']))),
        '@METHODS@': '\n'.join(f"{m['owner']}|{m['selector']}|{int(m['classMethod'])}" for m in profile['methods']),
        '@HEADER_AWK@': (SOURCES / 'private-shell-header.awk').read_text(encoding='utf-8'),
        '@SCAN_AWK@': (SOURCES / 'private-shell-scan.awk').read_text(encoding='utf-8'),
        '@CHAIN_AWK@': (SOURCES / 'private-shell-chained.awk').read_text(encoding='utf-8'),
    }
    script = (SOURCES / 'private-shell-reader.sh').read_text(encoding='utf-8')
    for key, value in values.items():
        script = script.replace(key, value)
    return script
