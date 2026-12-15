# Shared setup for the build scripts: machine-specific settings live in local.env (not in git).
cd "${0:A:h}/.." 2>/dev/null || true
[[ -f local.env ]] && source local.env
if [[ -n "$DEVELOPER_DIR" ]]; then
  if [[ ! -d "$DEVELOPER_DIR" ]]; then
    echo "Xcode non trovato in: $DEVELOPER_DIR" >&2
    echo "Collega il disco che contiene Xcode oppure correggi DEVELOPER_DIR in local.env." >&2
    exit 1
  fi
  export DEVELOPER_DIR
fi
SIGNING=()
[[ -n "$DEVELOPMENT_TEAM" ]] && SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
xcodegen generate -q
