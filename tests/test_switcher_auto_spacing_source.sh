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

config="sources/QiwoConfig.swift"
controller="sources/QiwoInputController.swift"
delegate="sources/QiwoApplicationDelegate.swift"
makefile="Makefile"
action_install="action-install.sh"
project="Qiwo.xcodeproj/project.pbxproj"
add_data_files="package/add_data_files"
gitmodules=".gitmodules"

assert_file "$config"
assert_file "$controller"
assert_file "$delegate"
assert_file "$makefile"
assert_file "$action_install"
assert_file "$project"
assert_file "$add_data_files"
assert_file "$gitmodules"

assert_grep "func[[:space:]]+autoCommitSpacingEnabled\\(" "$config"
assert_grep "user_config_open\\(\"user\"" "$config"
assert_grep "var/option/auto_commit_spacing" "$config"
# 自动空格是选择性开启、状态按设备记忆的功能，无保存值的机器必须以关闭起步
assert_grep "getBool\\(\"input/auto_commit_spacing\"\\)[[:space:]]*\\?\\?[[:space:]]*false" "$config"
assert_not_grep "getBool\\(\"input/auto_commit_spacing\"\\)[[:space:]]*\\?\\?[[:space:]]*true" "$config"

# 同一个默认值在 controller 里还有第二处兜底。它曾经写成
#   config?.autoCommitSpacingEnabled() ?? (config?.getBool(...) ?? true)
# ——两个分支都在 config 为 nil 时触发，于是 Rime 尚未就绪时默认是「开」。
# 这一处以前只被 commit_body 那个过宽的 awk 范围顺带扫到，收窄后就没人管了。
fallback_body="$(awk '/func fallbackAutoCommitSpacingEnabled\(\)/{f=1} f{print} f&&/^  \}$/{exit}' "$controller")"
[[ -n "$fallback_body" ]] || fail "fallbackAutoCommitSpacingEnabled() not found in $controller"
[[ "$fallback_body" == *"autoCommitSpacingEnabled()"* ]] ||
  fail "fallbackAutoCommitSpacingEnabled() does not delegate to QiwoConfig"
[[ "$fallback_body" != *"?? true"* ]] ||
  fail "fallbackAutoCommitSpacingEnabled() defaults auto spacing to on; it is opt-in"

create_session_body="$(awk '/func createSession\(\)/,/func updateAppOptions\(\)/' "$controller")"
[[ "$create_session_body" == *'rimeAPI.set_option(session, "auto_commit_spacing"'* ]] ||
  fail "createSession() does not seed the Rime auto_commit_spacing option"
[[ "$create_session_body" == *"fallbackAutoCommitSpacingEnabled()"* ]] ||
  fail "createSession() does not use the saved/config fallback value"

commit_body="$(awk '/func commit\(string: String\)/,/func show\(preedit:/' "$controller")"
[[ "$commit_body" == *'rimeAPI.get_option(session, "auto_commit_spacing")'* ]] ||
  fail "commit(string:) does not read the live Rime auto_commit_spacing option"
[[ "$commit_body" == *"fallbackAutoCommitSpacingEnabled()"* ]] ||
  fail "commit(string:) does not keep a config fallback"
[[ "$commit_body" == *"QiwoInputFormatter.formatCommitText"* ]] ||
  fail "commit(string:) does not format committed text"
[[ "$commit_body" == *"insertText(formattedString"* ]] ||
  fail "commit(string:) does not insert formattedString"

assert_grep "path[[:space:]]*=[[:space:]]*qiwo-rime-data" "$gitmodules"
assert_grep "LeaWron/qiwo-rime-data" "$gitmodules"
assert_not_grep "gaboolic/rime-frost" "$gitmodules"
assert_grep "QIWO_FROST_ROOT[[:space:]]*\?=[[:space:]]*qiwo-rime-data" "$makefile"
assert_not_grep "qiwo-ibusr/rime-frost" "$makefile"
assert_grep "git submodule update --init --recursive" "$makefile"
assert_grep "LeaWron/qiwo-rime-data" "$makefile"
assert_not_grep "gaboolic/rime-frost" "$makefile"
assert_grep "copy-rime-frost-data" "$makefile"
assert_grep "copy-rime-frost-data" "$action_install"
assert_grep "submodule update --init plum qiwo-rime-data" "$action_install"
# data/rime-frost 仍是暂存目录名（Xcode folder reference 指向它），只是内容
# 现在来自 qiwo-rime-data。把数据平铺进 SharedSupport 需要改 pbxproj，留待
# 能在 macOS 上构建验证时再做。
assert_grep "rime-frost in Copy Shared Support Files" "$project"
assert_grep "data/rime-frost" "$project"
assert_grep "data/rime-frost" "$add_data_files"
assert_grep "initializeBundledFrostIfNeeded\\(" "$delegate"
assert_grep "rime_frost\\.schema\\.yaml" "$delegate"
assert_grep "default\\.custom\\.yaml" "$delegate"
# 这些设置随分发数据提供，不再拼接进用户的 *.custom.yaml。旧做法在文件被手工
# 编辑过时会出错：首行写成 `patch: # 我的配置` 就匹配不上锚点，于是追加第二个
# 顶层 patch: 键，yaml-cpp 只取最后一个，用户原有的 schema_list 被静默丢弃。
assert_not_grep "ensureCustomYaml\(" "$delegate"
assert_not_grep "appendYamlPatchEntries\(" "$delegate"
assert_not_grep "switcher/hotkeys/@next" "$delegate"
assert_not_grep "switcher/save_options/@next" "$delegate"
assert_not_grep "switches/@next" "$delegate"

frost_default="qiwo-rime-data/default.yaml"
frost_schema="qiwo-rime-data/rime_frost.schema.yaml"
assert_file "$frost_default"
assert_file "$frost_schema"
assert_grep "^[[:space:]]*- F4" "$frost_default"
assert_grep "^[[:space:]]*- auto_commit_spacing" "$frost_default"
assert_grep "name: auto_commit_spacing" "$frost_schema"
assert_grep "关闭中英数字自动空格" "$frost_schema"
assert_grep "开启中英数字自动空格" "$frost_schema"

# 设备标识落在 sync/ 目录名、WebDAV 路径段与双引号 YAML 标量里，白名单规则
# 与 qiwo-sync-core / qiwo-android / qiwo-lin 一致
installation_helper="sources/QiwoInstallationHelper.swift"
assert_file "$installation_helper"
assert_grep "character.isNumber" "$installation_helper"
assert_not_grep "of: \\\" \\\", with" "$installation_helper"

echo "PASS: macOS switcher auto spacing source checks"
