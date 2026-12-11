#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_file() {
  local path="$1"
  [[ -f "$path" ]] || fail "missing $path"
}

assert_grep() {
  local pattern="$1"
  local path="$2"
  grep -Eq -- "$pattern" "$path" || fail "missing pattern in $path: $pattern"
}

assert_not_grep() {
  local pattern="$1"
  local path="$2"
  ! grep -Eq -- "$pattern" "$path" || fail "unexpected pattern in $path: $pattern"
}

assert_contains() {
  local text="$1"
  local path="$2"
  grep -Fq -- "$text" "$path" || fail "missing text in $path: $text"
}

wrapper="sources/QiwoInputFormatter.swift"
bridging_header="sources/Qiwo-Bridging-Header.h"
config="data/squirrel.yaml"
controller="sources/QiwoInputController.swift"
project="Qiwo.xcodeproj/project.pbxproj"
gitmodules=".gitmodules"
commit_ci=".github/workflows/commit-ci.yml"
pull_request_ci=".github/workflows/pull-request-ci.yml"
release_ci=".github/workflows/release-ci.yml"

assert_file "$wrapper"
assert_file "$bridging_header"
assert_file "$config"
assert_file "$controller"
assert_file "$project"
assert_file "$gitmodules"
assert_file "$commit_ci"
assert_file "$pull_request_ci"
assert_file "$release_ci"

assert_grep "struct[[:space:]]+QiwoInputFormatter|enum[[:space:]]+QiwoInputFormatter|final[[:space:]]+class[[:space:]]+QiwoInputFormatter" "$wrapper"
assert_grep "QiwoInputFormatOptions" "$wrapper"
assert_grep "qiwo_input_format_commit_text" "$wrapper"
assert_grep "qiwo_input_format_free_string" "$wrapper"
assert_grep "beforeCursor:[[:space:]]*String\\?|beforeCursor[[:space:]]*=[[:space:]]*nil" "$wrapper"
assert_grep "afterCursor:[[:space:]]*String\\?|afterCursor[[:space:]]*=[[:space:]]*nil" "$wrapper"
assert_grep "auto_spacing_enabled[[:space:]]*=[[:space:]]*enabled" "$wrapper"

assert_grep "#import[[:space:]]+<qiwo_input_format\\.h>" "$bridging_header"

assert_grep "^input:" "$config"
# 必须是 false：这是「没有保存过选择」的机器的起点。曾经是 true，静默盖过
# QiwoConfig 自己的 ?? false，让 macOS 上默认开启、而 Windows 上默认关闭。
assert_grep "^[[:space:]]+auto_commit_spacing:[[:space:]]*false([[:space:]]*(#.*)?)?$" "$config"
assert_not_grep "^[[:space:]]+auto_commit_spacing:[[:space:]]*true([[:space:]]*(#.*)?)?$" "$config"

commit_body="$(awk '/func commit\(string: String, bypassSpacing: Bool/{f=1} f{print} f&&/^  \}$/{exit}' "$controller")"
[[ "$commit_body" == *"QiwoInputFormatter"* ]] || fail "commit(string:) does not call QiwoInputFormatter"
[[ "$commit_body" == *"fallbackAutoCommitSpacingEnabled()"* ]] ||
  fail "commit(string:) does not fall back through fallbackAutoCommitSpacingEnabled()"
[[ "$commit_body" != *"?? true"* ]] ||
  fail "commit(string:) defaults auto spacing to on; it is opt-in"
[[ "$commit_body" == *"beforeCursor: surroundingText?.beforeCursor"* ]] || fail "commit(string:) does not pass before-cursor context"
[[ "$commit_body" == *"afterCursor: surroundingText?.afterCursor"* ]] || fail "commit(string:) does not pass after-cursor context"
[[ "$commit_body" == *"insertText(formattedString"* ]] || fail "commit(string:) does not insert formattedString"
assert_grep "commitDirectInputIfNeeded\\(event:" "$controller"
assert_grep "formattedString != text" "$controller"
assert_grep "modifiers\\.contains\\(\\.command\\).*modifiers\\.contains\\(\\.control\\).*modifiers\\.contains\\(\\.option\\)" "$controller"
assert_grep "markedRange\\(\\)" "$controller"
assert_grep "selectedRange\\(\\)" "$controller"
assert_grep "attributedSubstring\\(from:" "$controller"

direct_body="$(awk '/private func commitDirectInputIfNeeded/,/private func fallbackAutoCommitSpacingEnabled/' "$controller")"
[[ "$direct_body" == *"surroundingTextForDirectInput(client: client)"* ]] ||
  fail "direct input fallback must use selected-range surrounding context"
[[ "$direct_body" != *"surroundingTextForCommit(client: client)"* ]] ||
  fail "direct input fallback must not reuse commit replacement context"

direct_context_body="$(awk '/private func surroundingTextForDirectInput/,/private func surroundingText\(client:/' "$controller")"
[[ "$direct_context_body" == *"client.selectedRange()"* ]] ||
  fail "direct input surrounding context must be based on selectedRange()"
[[ "$direct_context_body" != *"commitReplacementRange(client: client)"* ]] ||
  fail "direct input surrounding context must not prefer markedRange()"

assert_grep "QiwoInputFormatter\\.swift" "$project"
assert_grep "\\$\\(SRCROOT\\)/qiwo-input-format-core/qiwo-input-format/include" "$project"
assert_grep "cargo build -p qiwo-input-format" "$project"
assert_contains 'build_archs=\"${ARCHS:-$(uname -m)}\"' "$project"
assert_contains 'aarch64-apple-darwin' "$project"
assert_contains 'x86_64-apple-darwin' "$project"
assert_contains 'cargo build -p qiwo-input-format $cargo_args --target \"$rust_target\"' "$project"
assert_contains 'lipo -create $built_libs -output \"$SRCROOT/lib/libqiwo_input_format.dylib\"' "$project"
assert_grep "install_name_tool -id @rpath/libqiwo_input_format\\.dylib" "$project"
assert_grep "\\$\\(SRCROOT\\)/lib" "$project"
assert_grep "-lqiwo_input_format" "$project"
assert_grep "libqiwo_input_format\\.dylib" "$project"
assert_grep "path[[:space:]]*=[[:space:]]*qiwo-input-format-core" "$gitmodules"
assert_grep "url[[:space:]]*=[[:space:]]*https://github\\.com/LeaWron/qiwo-input-format-core\\.git" "$gitmodules"
for workflow in "$commit_ci" "$pull_request_ci" "$release_ci"; do
  assert_contains "Contents/MacOS/qiwo-sync/qiwo-rime-sync" "$workflow"
  if grep -Fq "Contents/Resources/qiwo-sync/qiwo-rime-sync" "$workflow"; then
    fail "$workflow still checks the sync tool under Contents/Resources"
  fi
done
if grep -q "\\$\\(SRCROOT\\)/\\.\\./qiwo-input-format-core" "$project"; then
  fail "project still references sibling qiwo-input-format-core instead of the submodule"
fi

echo "PASS: macOS input format source integration checks"
