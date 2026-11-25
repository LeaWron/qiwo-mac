.PHONY: all install deps release debug setup

all: release
install: local-install-disabled

# ── Auto-setup: ensure submodules exist ────────────────────────

LIBRIME_CM = librime/CMakeLists.txt
LIBRIME_DEPS_CM = \
	librime/deps/glog/CMakeLists.txt \
	librime/deps/googletest/CMakeLists.txt \
	librime/deps/leveldb/CMakeLists.txt \
	librime/deps/marisa-trie/CMakeLists.txt \
	librime/deps/opencc/CMakeLists.txt \
	librime/deps/yaml-cpp/CMakeLists.txt
PLUM_MF = plum/Makefile
SPARKLE_XP = Sparkle/Sparkle.xcodeproj
RIME_FROST_SCHEMA = qiwo-rime-data/rime_frost.schema.yaml

setup:
	@missing_librime_deps=0; \
	for f in $(LIBRIME_DEPS_CM); do \
		[ -f "$$f" ] || missing_librime_deps=1; \
	done; \
	if [ ! -f $(LIBRIME_CM) ] || [ ! -f $(PLUM_MF) ] || [ ! -d $(SPARKLE_XP) ] || [ ! -f $(RIME_FROST_SCHEMA) ] || [ "$$missing_librime_deps" -eq 1 ]; then \
		echo "*** Missing submodules, initializing..."; \
		if [ -f .gitmodules ] || [ -d .git ]; then \
			git submodule update --init --recursive; \
		fi; \
		[ ! -f $(LIBRIME_CM) ] && git clone --depth 1 https://github.com/rime/librime.git librime && cd librime && git submodule update --init --recursive --depth 1; \
		[ ! -f $(PLUM_MF) ]    && git clone --depth 1 https://github.com/rime/plum.git plum; \
		[ ! -f $(RIME_FROST_SCHEMA) ] && git clone --depth 1 -b main https://github.com/LeaWron/qiwo-rime-data.git qiwo-rime-data; \
		[ ! -d $(SPARKLE_XP) ] && git clone --depth 1 https://github.com/sparkle-project/Sparkle.git Sparkle; \
		if [ -f $(LIBRIME_CM) ]; then \
			git -C librime submodule update --init --recursive; \
		fi; \
	fi

deps: setup

RIME_BIN_DIR = librime/dist/bin
RIME_LIB_DIR = librime/dist/lib
DERIVED_DATA_PATH = build

RIME_LIBRARY_FILE_NAME = librime.1.dylib
RIME_LIBRARY = lib/$(RIME_LIBRARY_FILE_NAME)

RIME_DEPS = librime/lib/libmarisa.a \
	librime/lib/libleveldb.a \
	librime/lib/libopencc.a \
	librime/lib/libyaml-cpp.a
PLUM_DATA = bin/rime-install \
	data/plum/default.yaml \
	data/plum/symbols.yaml \
	data/plum/essay.txt
QIWO_FROST_ROOT ?= qiwo-rime-data
RIME_FROST_DATA = data/rime-frost/rime_frost.schema.yaml
OPENCC_DATA = data/opencc/TSCharacters.ocd2 \
	data/opencc/TSPhrases.ocd2 \
	data/opencc/t2s.json
SPARKLE_FRAMEWORK = Frameworks/Sparkle.framework
PACKAGE = package/Qiwo.pkg
DEPS_CHECK = $(RIME_LIBRARY) $(PLUM_DATA) $(RIME_FROST_DATA) $(OPENCC_DATA) $(SPARKLE_FRAMEWORK)

OPENCC_DATA_OUTPUT = librime/share/opencc/*.*
PLUM_DATA_OUTPUT = plum/output/*.*
PLUM_OPENCC_OUTPUT = plum/output/opencc/*.*
RIME_PACKAGE_INSTALLER = plum/rime-install

INSTALL_NAME_TOOL = $(shell xcrun -find install_name_tool)
INSTALL_NAME_TOOL_ARGS = -add_rpath @loader_path/../Frameworks

.PHONY: librime copy-rime-binaries

$(RIME_LIBRARY): | setup
	$(MAKE) librime

$(RIME_DEPS): | setup
	@mkdir -p .bin; \
	printf '#!/bin/sh\nexec /usr/bin/python3 "$$@"\n' > .bin/python; \
	chmod +x .bin/python
	PATH="$$PWD/.bin:$$PATH" $(MAKE) -C librime deps NOPARALLEL=1 -j$$(sysctl -n hw.ncpu 2>/dev/null || echo 4)

librime: $(RIME_DEPS)
	$(MAKE) -C librime release install
	$(MAKE) copy-rime-binaries

copy-rime-binaries:
	cp -L $(RIME_LIB_DIR)/$(RIME_LIBRARY_FILE_NAME) lib/
	cp -pR $(RIME_LIB_DIR)/rime-plugins lib/ 2>/dev/null || true
	cp $(RIME_BIN_DIR)/rime_deployer bin/
	cp $(RIME_BIN_DIR)/rime_dict_manager bin/
	$(INSTALL_NAME_TOOL) $(INSTALL_NAME_TOOL_ARGS) bin/rime_deployer
	$(INSTALL_NAME_TOOL) $(INSTALL_NAME_TOOL_ARGS) bin/rime_dict_manager

.PHONY: data plum-data opencc-data copy-plum-data copy-rime-frost-data copy-opencc-data

data: plum-data opencc-data

$(PLUM_DATA): | setup
	$(MAKE) plum-data

$(OPENCC_DATA): | setup
	$(MAKE) opencc-data

$(RIME_FROST_DATA):
	$(MAKE) copy-rime-frost-data

plum-data:
	if [ -f plum/Makefile ]; then $(MAKE) -C plum; fi
ifdef PLUM_TAG
	rime_dir=plum/output bash plum/rime-install $(PLUM_TAG)
endif
	if [ -f plum/Makefile ]; then $(MAKE) copy-plum-data; fi

opencc-data:
	$(MAKE) -C librime deps/opencc
	$(MAKE) copy-opencc-data

copy-plum-data:
	mkdir -p data/plum
	cp $(PLUM_DATA_OUTPUT) data/plum/
	cp $(RIME_PACKAGE_INSTALLER) bin/

copy-rime-frost-data:
	test -f "$(QIWO_FROST_ROOT)/rime_frost.schema.yaml"
	rm -rf data/rime-frost
	mkdir -p data/rime-frost
	cp -R "$(QIWO_FROST_ROOT)/." data/rime-frost/
	rm -rf data/rime-frost/.git

copy-opencc-data:
	mkdir -p data/opencc
	cp $(OPENCC_DATA_OUTPUT) data/opencc/
	cp $(PLUM_OPENCC_OUTPUT) data/opencc/ > /dev/null 2>&1 || true

deps: librime data

# librime 的 shared_data_dir 就是 Qiwo.app/Contents/SharedSupport 本身，它不会
# 去看 SharedSupport/rime-frost/ 这样的子目录。此前内置数据是以 rime-frost/
# 子目录整棵塞进 bundle，再由 app 在运行时拷进 ~/Library/Rime——而那份拷贝
# 是「只拷目标端不存在的文件」，所以新版本里修好的方案、词典、lua 脚本
# 永远到不了已经跑过一次 app 的用户，且首次运行中断会留下一份残缺且无法自愈
# 的数据；安装时的 `Qiwo --build` 预编译也因为看不到这些方案而形同虚设。
#
# 改成构建期扁平铺进 SharedSupport，与 Windows（output\data）和
# Linux（/usr/share/qiwo/rime-data）一致：共享层整体由安装覆盖，用户目录只放
# 个人文件。
#
# 必须在 xcodebuild 之后执行：14 个同名文件（default.yaml、essay.txt、
# symbols.yaml、punctuation.yaml、key_bindings.yaml，以及 bopomofo / cangjie5 /
# stroke 各方案）以 qiwo-rime-data 为准，与 build.bat 的覆盖顺序一致。
.PHONY: stage-shared-data
XCODE_CONFIGURATION ?= Release
SHARED_SUPPORT_DIR = $(DERIVED_DATA_PATH)/Build/Products/$(XCODE_CONFIGURATION)/Qiwo.app/Contents/SharedSupport

stage-shared-data:
	# Official librime ships optional engines as dynamic plugins.
	test -f lib/rime-plugins/librime-lua.dylib
	mkdir -p "$(SHARED_SUPPORT_DIR)/../Frameworks/rime-plugins"
	ditto lib/rime-plugins "$(SHARED_SUPPORT_DIR)/../Frameworks/rime-plugins"
	test -f "$(RIME_FROST_DATA)"
	test -d "$(SHARED_SUPPORT_DIR)"
	ditto "data/rime-frost" "$(SHARED_SUPPORT_DIR)"
	rm -rf "$(SHARED_SUPPORT_DIR)/.git" "$(SHARED_SUPPORT_DIR)/.github" "$(SHARED_SUPPORT_DIR)/tools" "$(SHARED_SUPPORT_DIR)/README.md"
	# 内置数据是 GPL-3.0：§4 许可证随分发，§5(a) 声明改动。与 build.bat 一致。
	if [ -f "$(SHARED_SUPPORT_DIR)/LICENSE" ]; then mv "$(SHARED_SUPPORT_DIR)/LICENSE" "$(SHARED_SUPPORT_DIR)/LICENSE.rime-data.txt"; fi
	python3 tools/stage-editor-defaults.py "$(SHARED_SUPPORT_DIR)"
	# 这几条各自对应一个曾经真实存在的缺口，装不全时立刻失败而不是发出去
	test -f "$(SHARED_SUPPORT_DIR)/default.yaml"
	test -f "$(SHARED_SUPPORT_DIR)/rime_frost.schema.yaml"
	test -f "$(SHARED_SUPPORT_DIR)/lua/corrector.lua"
	test -f "$(SHARED_SUPPORT_DIR)/opencc/TSCharacters.ocd2"
	test -f "$(SHARED_SUPPORT_DIR)/LICENSE.rime-data.txt"
	test -f "$(SHARED_SUPPORT_DIR)/QIWO-CHANGES.md"
	test ! -d "$(SHARED_SUPPORT_DIR)/rime-frost"
	grep -q auto_commit_spacing "$(SHARED_SUPPORT_DIR)/default.yaml"

ifdef ARCHS
BUILD_SETTINGS += ARCHS="$(ARCHS)"
BUILD_SETTINGS += ONLY_ACTIVE_ARCH=NO
_=$() $()
export CMAKE_OSX_ARCHITECTURES = $(subst $(_),;,$(ARCHS))
endif

MACOSX_DEPLOYMENT_TARGET ?= 13.0
export MACOSX_DEPLOYMENT_TARGET
BUILD_SETTINGS += MACOSX_DEPLOYMENT_TARGET="$(MACOSX_DEPLOYMENT_TARGET)"

BUILD_SETTINGS += COMPILER_INDEX_STORE_ENABLE=YES

release: $(DEPS_CHECK) | setup
	mkdir -p $(DERIVED_DATA_PATH)
	bash package/add_data_files
	xcodebuild -project Qiwo.xcodeproj -configuration Release -scheme Qiwo -derivedDataPath $(DERIVED_DATA_PATH) $(BUILD_SETTINGS) build
	$(MAKE) stage-shared-data XCODE_CONFIGURATION=Release

debug: $(DEPS_CHECK) | setup
	mkdir -p $(DERIVED_DATA_PATH)
	bash package/add_data_files
	xcodebuild -project Qiwo.xcodeproj -configuration Debug -scheme Qiwo -derivedDataPath $(DERIVED_DATA_PATH)  $(BUILD_SETTINGS) build
	$(MAKE) stage-shared-data XCODE_CONFIGURATION=Debug

.PHONY: sparkle copy-sparkle-framework

$(SPARKLE_FRAMEWORK):
	git submodule update --init --recursive Sparkle 2>/dev/null || true
	$(MAKE) sparkle

sparkle:
	xcodebuild -project Sparkle/Sparkle.xcodeproj -configuration Release $(BUILD_SETTINGS) build
	$(MAKE) copy-sparkle-framework

package/generate_keys:
	xcodebuild -project Sparkle/Sparkle.xcodeproj -scheme generate_keys -configuration Release -derivedDataPath Sparkle/build $(BUILD_SETTINGS) build
	cp Sparkle/build/Build/Products/Release/generate_keys package/

package/sign_update:
	xcodebuild -project Sparkle/Sparkle.xcodeproj -scheme sign_update -configuration Release -derivedDataPath Sparkle/build $(BUILD_SETTINGS) build
	cp Sparkle/build/Build/Products/Release/sign_update package/

copy-sparkle-framework:
	mkdir -p Frameworks
	cp -RP Sparkle/build/Release/Sparkle.framework Frameworks/

clean-sparkle:
	rm -rf Frameworks/* > /dev/null 2>&1 || true
	rm -rf Sparkle/build > /dev/null 2>&1 || true

.PHONY: package archive

$(PACKAGE):
ifdef DEV_ID
	bash package/sign_app "$(DEV_ID)" "$(DERIVED_DATA_PATH)"
endif
	bash package/make_package "$(DERIVED_DATA_PATH)"
ifdef DEV_ID
	productsign --sign "Developer ID Installer: $(DEV_ID)" package/Qiwo.pkg package/Qiwo-signed.pkg
	rm package/Qiwo.pkg
	mv package/Qiwo-signed.pkg package/Qiwo.pkg
	xcrun notarytool submit package/Qiwo.pkg --keychain-profile "$(DEV_ID)" --wait
	xcrun stapler staple package/Qiwo.pkg
endif

package: release $(PACKAGE)

archive: package package/sign_update
	bash package/make_archive

DSTROOT = /Library/Input Methods
SQUIRREL_APP_ROOT = $(DSTROOT)/Qiwo.app

.PHONY: permission-check install-debug install-release local-install-disabled

permission-check:
	[ -w "$(DSTROOT)" ] || sudo chown ${USER} "$(DSTROOT)" 2>/dev/null || true
	[ ! -d "$(SQUIRREL_APP_ROOT)" ] || [ -w "$(SQUIRREL_APP_ROOT)" ] || sudo chown -R ${USER} "$(SQUIRREL_APP_ROOT)" 2>/dev/null || true

install-debug: local-install-disabled

install-release: local-install-disabled

local-install-disabled:
	@echo "Local source installation is disabled."
	@echo "Download Qiwo-macOS-*.tar.gz from GitHub Actions or a release, extract it, then run ./install.sh inside the artifact."
	@exit 1

.PHONY: clean clean-deps

clean:
	rm -rf build > /dev/null 2>&1 || true
	rm build.log > /dev/null 2>&1 || true
	rm bin/* > /dev/null 2>&1 || true
	rm lib/* > /dev/null 2>&1 || true
	rm lib/rime-plugins/* > /dev/null 2>&1 || true
	rm data/plum/* > /dev/null 2>&1 || true
	rm -rf data/rime-frost > /dev/null 2>&1 || true
	rm data/opencc/* > /dev/null 2>&1 || true

clean-package:
	rm -rf package/*appcast.xml > /dev/null 2>&1 || true
	rm -rf package/*.pkg > /dev/null 2>&1 || true
	rm -rf package/sign_update > /dev/null 2>&1 || true

clean-deps:
	$(MAKE) -C plum clean
	$(MAKE) -C librime clean
	rm -rf librime/dist > /dev/null 2>&1 || true
	$(MAKE) clean-sparkle
