#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/Scripts/build-support.sh"

while IFS= read -r -d '' legacy_app; do
  case "$legacy_app" in
    "$ROOT"/*/PowerTools.app|"$ROOT"/PowerTools.app) ;;
    *)
      echo "Refusing to remove unexpected legacy app path: $legacy_app" >&2
      exit 64
      ;;
  esac
  echo "Removing legacy runnable product: $legacy_app"
  potliji_unregister_legacy_app_bundle "$legacy_app"
  rm -rf -- "$legacy_app"
done < <(
  find "$ROOT" -type d -name PowerTools.app -prune -print0
)

if [[ -L "$ROOT/build" ]]; then
  echo "Refusing to clean extension products through a symlinked build directory: $ROOT/build" >&2
  exit 64
fi

for legacy_extension in \
  "$ROOT/build/PowerToolsSafariExtension.appex" \
  "$ROOT/build/PowerToolsShareExtension.appex"
do
  case "$legacy_extension" in
    "$ROOT/build/PowerToolsSafariExtension.appex"|"$ROOT/build/PowerToolsShareExtension.appex") ;;
    *)
      echo "Refusing to remove unexpected legacy extension path: $legacy_extension" >&2
      exit 64
      ;;
  esac

  [[ -e "$legacy_extension" || -L "$legacy_extension" ]] || continue
  if [[ ! -d "$legacy_extension" || -L "$legacy_extension" ]]; then
    echo "Refusing to remove unexpected legacy extension object: $legacy_extension" >&2
    exit 64
  fi

  echo "Removing legacy extension product: $legacy_extension"
  if command -v pluginkit >/dev/null 2>&1; then
    pluginkit -r "$legacy_extension" >/dev/null 2>&1 || true
  fi
  rm -rf -- "$legacy_extension"
done

while IFS= read -r -d '' directory; do
  case "$directory" in
    "$ROOT"/DerivedData*) ;;
    *)
      echo "Refusing to remove unexpected path: $directory" >&2
      exit 64
      ;;
  esac

  [[ -e "$directory" ]] || continue
  echo "Removing legacy build output: $directory"
  potliji_unregister_apps_under "$directory"
  rm -rf -- "$directory"
done < <(
  find "$ROOT" -mindepth 1 -maxdepth 1 -type d -name 'DerivedData*' -print0
)

potliji_assert_canonical_repo_app "$ROOT"

if [[ -d "$ROOT/build/PotliJi.app" ]]; then
  potliji_register_canonical_app "$ROOT/build/PotliJi.app"
fi

echo "Legacy developer build outputs are clean."
