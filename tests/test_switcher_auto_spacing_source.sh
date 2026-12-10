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
# 内置数据必须扁平落在 SharedSupport 下——librime 的 shared_data_dir 就是它，
# 不会去看 SharedSupport/rime-frost/ 这样的子目录。此前是把整棵树以
# rime-frost/ 子目录塞进 bundle，再由 app 运行时拷进 ~/Library/Rime，而那份
# 拷贝只拷目标端不存在的文件，新版本修好的方案/词典/lua 永远到不了老用户；
# 安装时的 `Qiwo --build` 预编译也因为看不到这些方案而形同虚设。
assert_not_grep "rime-frost in Copy Shared Support Files" "$project"
assert_not_grep "path = \"data/rime-frost\"" "$project"
assert_not_grep "add_frost_folder" "$add_data_files"

# 改由 Makefile 在 xcodebuild 之后铺进 SharedSupport，并就地验数据装全了
assert_grep "^stage-shared-data:" "$makefile"
assert_grep "stage-shared-data XCODE_CONFIGURATION=Release" "$makefile"
assert_grep "SHARED_SUPPORT_DIR" "$makefile"
assert_contains '"$(QIWO_FROST_ROOT)/tools/stage_distribution.py" "$(QIWO_FROST_ROOT)" "$(SHARED_SUPPORT_DIR)"' "$makefile"
for staged in default.yaml rime_frost.schema.yaml lua/corrector.lua LICENSE.rime-data.txt; do
  assert_contains '$(SHARED_SUPPORT_DIR)/'"${staged}" "$makefile"
done

# 共享构建工具剔除开发目录，Makefile 继续防御性检查清理 tools/。
assert_contains '$(SHARED_SUPPORT_DIR)/tools' "$makefile"

# 运行时那份拷贝必须彻底消失，而不是留着不调用
assert_not_grep "initializeBundledFrostIfNeeded" "$delegate"
assert_not_grep "copyBundledFrostResources" "$delegate"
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
# 与 qiwo-sync-core / qiwo-android / qiwo-ibus 一致
installation_helper="sources/QiwoInstallationHelper.swift"
assert_file "$installation_helper"
assert_grep "character.isNumber" "$installation_helper"
assert_not_grep "of: \\\" \\\", with" "$installation_helper"

echo "PASS: macOS switcher auto spacing source checks"
