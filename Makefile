# Builds the app, "Dota 2 Launcher Intel.app" (built as src/bin/Dota2Launcher.app), which
# contains everything it needs. Intel port of vprodan/dota-2-launcher: everything in it is x86_64, the ValveResourceFormat
# CLI is built from source for osx-x64, and the experimental KosmicKrisp and text-library options are not part of it.
#   make               fetch + build Fossilize and build the ValveResourceFormat CLI from source (first time), then the app
#   make install       copy it to "/Applications/Dota 2 Launcher Intel.app" (PREFIX=<folder> for another folder)
#   make dist          zip "Dota 2 Launcher Intel.app": dist/Dota2LauncherIntel-<version>.zip
#   make vcsexport     the shader lister alone (part of `make`; needs the .NET 9 SDK)
#   make experiments   optional: the capture hook, fozmodules and fozjoin (experiments/misslog builds
#                      with its own `make -C`)
#   make clean         build output; `make distclean` also the Fossilize build, vendor/vrf, vendor/kosmickrisp,
#                      vendor/textlibs and the patches
# Needs Xcode 26 (or its command line tools), cmake, ninja, git, the .NET 9 SDK (the shader lister) and the .NET 11 SDK
# (the ValveResourceFormat CLI; VRF_DOTNET=<folder> if it is not in DOTNET). Build from a git clone (the Fossilize
# submodule). Uses the network once, to fetch Fossilize, the ValveResourceFormat source (checked against the commit and
# SHA-256 pinned here) and its NuGet packages. A Dota 2 install is not needed to build.
FOZ := vendor/Fossilize
PATCHES := patches/fossilize-macos-prctl.patch patches/fossilize-readonly-pipeline-cache.patch

all: deps vrf vcsexport
	$(MAKE) -C src VRF_VERSION=$(VRF_VERSION)

# The ValveResourceFormat CLI (MIT; Source2Viewer-CLI), bundled into the app: the rebuild reads the game files with it,
# and the shader lister (src/VcsExport.cs) was written against this version, which it runs inside as a .NET startup hook
# (DOTNET_STARTUP_HOOKS).
# Intel port: VRF 21.1 publishes no macOS x64 CLI (its release notes: "Removed the macOS x64 ... builds"), so it is built
# here from VRF's own source at the 21.1 tag, the way VRF's CI publishes its other CLIs (.github/workflows/build.yml there:
# `dotnet publish --configuration Release --self-contained --runtime <rid> -p:RunAnalyzersDuringBuild=false
# -p:PublishReadyToRun=true CLI/CLI.csproj`; CLI.csproj sets PublishSingleFile). That publish is neither trimmed nor
# NativeAOT (CLI.csproj sets neither PublishTrimmed nor PublishAot), so startup hooks stay supported; the build checks
# that the runtimeconfig it was published with does not turn them off.
# The source is pinned twice: the tag's commit (git checks the content against it) and the SHA-256 of
# `git archive --format=tar <commit>` (what is built is extracted from that archive). It needs the .NET SDK VRF's
# global.json names (11.0.1xx): VRF_DOTNET=<folder with the dotnet command> (default: DOTNET). The analysers and
# warnings-as-errors are off (they decide nothing in the output), and so are the source-control queries (the build
# folder is not a git checkout). vendor/vrf/SHA256SUMS records the hashes of what was built (a publish is not
# byte-for-byte reproducible, so they are recorded, not pinned).
# To move to another version: change VRF_VERSION, VRF_COMMIT and VRF_SRC_SHA256, delete vendor/vrf, check the lister.
VRF_VERSION := 21.1
VRF_COMMIT := 942df5b37ebbde6153f6c488880b91d4bed003e6
VRF_SRC_SHA256 := fe5cc0cd67a135234d6cdc800671fb6c8f84709a9c9789cd13f34e252c774157
VRF_LICENSE_SHA256 := 19549e9b3203eaf3938f35f98e63fc6b166a16af29936affa3df6ec7e2ae7f8d
VRF_REPO := https://github.com/ValveResourceFormat/ValveResourceFormat.git
VRF_RID := osx-x64
VRF_DOTNET ?= $(DOTNET)
VRF_SRC := vendor/vrf-src
vrf: vendor/vrf/Source2Viewer-CLI vendor/vrf/LICENSE
vendor/vrf/Source2Viewer-CLI:
	@test -x "$(VRF_DOTNET)/dotnet" || { echo "vrf: no dotnet in VRF_DOTNET=$(VRF_DOTNET) (VRF $(VRF_VERSION) needs the .NET 11 SDK)" >&2; exit 1; }
	rm -rf $(VRF_SRC) vendor/vrf/Source2Viewer-CLI vendor/vrf/*.dylib && mkdir -p $(VRF_SRC) vendor/vrf
	git clone --quiet --depth 1 --branch $(VRF_VERSION) --no-checkout $(VRF_REPO) $(VRF_SRC)/git
	test "$$(git -C $(VRF_SRC)/git rev-parse 'HEAD^{commit}')" = "$(VRF_COMMIT)" || { echo "vrf: tag $(VRF_VERSION) is not commit $(VRF_COMMIT)" >&2; exit 1; }
	git -C $(VRF_SRC)/git archive --format=tar -o ../source.tar $(VRF_COMMIT)
	echo "$(VRF_SRC_SHA256)  $(VRF_SRC)/source.tar" | shasum -a 256 -c -
	mkdir -p $(VRF_SRC)/src && tar -xf $(VRF_SRC)/source.tar -C $(VRF_SRC)/src
	cd $(VRF_SRC)/src && env -u GITHUB_RUN_NUMBER -u GITHUB_REF_TYPE -u CI DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 \
		DOTNET_CLI_HOME="$(abspath $(VRF_SRC))/home" NUGET_PACKAGES="$(abspath $(VRF_SRC))/nuget" \
		"$(VRF_DOTNET)/dotnet" publish CLI/CLI.csproj --configuration Release --self-contained --runtime $(VRF_RID) \
		-p:PublishReadyToRun=true -p:RunAnalyzersDuringBuild=false -p:TreatWarningsAsErrors=false -p:EnforceCodeStyleInBuild=false \
		-p:EnableSourceControlManagerQueries=false -p:EnableSourceLink=false -p:ContinuousIntegrationBuild=false \
		-p:PublishTrimmed=false -p:PublishAot=false -p:PathMap="$(abspath $(VRF_SRC))/src=/_/" \
		--output "$(abspath $(VRF_SRC))/publish"
	@# startup hooks must not be switched off (VcsExport.dll is one): the runtime reads this from the bundled runtimeconfig
	@! grep -rq '"System.StartupHookProvider.IsSupported": false' $(VRF_SRC)/src/CLI/bin $(VRF_SRC)/src/CLI/obj 2>/dev/null \
		|| { echo "vrf: the publish turned startup hooks off" >&2; exit 1; }
	cp $(VRF_SRC)/publish/Source2Viewer-CLI vendor/vrf/
	for f in $(VRF_SRC)/publish/*.dylib; do [ -e "$$f" ] && cp "$$f" vendor/vrf/; done; true
	cp $(VRF_SRC)/src/THIRD_PARTY_NOTICES.txt vendor/vrf/
	chmod +x vendor/vrf/Source2Viewer-CLI
	@ls -l vendor/vrf; lipo -archs vendor/vrf/Source2Viewer-CLI
	(cd vendor/vrf && echo "# ValveResourceFormat $(VRF_VERSION), commit $(VRF_COMMIT), $(VRF_RID), built $$(date -u +%Y-%m-%dT%H:%MZ)" && \
		shasum -a 256 Source2Viewer-CLI $$(ls *.dylib 2>/dev/null)) > vendor/vrf/SHA256SUMS
	@cat vendor/vrf/SHA256SUMS
	rm -rf $(VRF_SRC)
vendor/vrf/LICENSE:
	mkdir -p vendor/vrf
	curl -fsSL --retry 3 -o $@ https://raw.githubusercontent.com/ValveResourceFormat/ValveResourceFormat/$(VRF_VERSION)/LICENSE
	echo "$(VRF_LICENSE_SHA256)  $@" | shasum -a 256 -c -

# Fossilize is a git submodule pinned to the commit this was developed against. It is built for
# x86_64 on purpose: Dota 2 for macOS is an x86_64 program (native on an Intel Mac) and these pieces have to
# match the game's MoltenVK. The patches (a one-line macOS build fix; FOSSILIZE_PIPELINE_CACHE_READONLY=1
# for replays that must not rewrite the cache file) are applied to the working tree only (the submodule
# is marked "ignore = dirty"). After moving the submodule to another commit, run `make distclean` first.
# The binaries must not carry the checkout's path (Fossilize's asserts print __FILE__): it is mapped to "." here and in
# src/Makefile, and `make dist` refuses a package with the checkout's or the home folder's path in it. A Fossilize
# build from before this flag still has the path: `make distclean` once.
PREFIX_MAP := -ffile-prefix-map=$(CURDIR)=.
deps: $(FOZ)/build-x86_64/cli/fossilize-replay
$(FOZ)/build-x86_64/cli/fossilize-replay: $(PATCHES)
	git submodule update --init $(FOZ)
	git -C $(FOZ) submodule update --init --depth 1 rapidjson cli/volk cli/SPIRV-Headers cli/SPIRV-Tools cli/SPIRV-Cross
	@for p in $(PATCHES); do \
		if git -C $(FOZ) apply --check ../../$$p 2>/dev/null; then git -C $(FOZ) apply ../../$$p; \
		elif ! git -C $(FOZ) apply --reverse --check ../../$$p 2>/dev/null; then \
			echo "$$p neither applies nor is already applied (Fossilize moved?)" >&2; exit 1; fi; done
	cmake -S $(FOZ) -B $(FOZ)/build-x86_64 -G Ninja \
		-DCMAKE_C_FLAGS="$(PREFIX_MAP)" -DCMAKE_CXX_FLAGS="$(PREFIX_MAP)" \
		-DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 -DCMAKE_BUILD_TYPE=Release \
		-DFOSSILIZE_VULKAN_LAYER=OFF -DFOSSILIZE_TESTS=OFF -DFOSSILIZE_CLI=ON -DFOSSILIZE_REPLAYER_SPIRV_VAL=OFF \
		-DSPIRV_SKIP_TESTS=ON -DSPIRV_SKIP_EXECUTABLES=ON
	cmake --build $(FOZ)/build-x86_64 --target fossilize fossilize-replay fossilize-merge-db

# The app is built as src/bin/Dota2Launcher.app (no spaces, so make can handle the path)
# and installed and shipped under its display name.
APP_NAME := Dota 2 Launcher Intel.app
ZIP_NAME := Dota2LauncherIntel
BUILT := src/bin/Dota2Launcher.app

# PREFIX: another folder to install into (tests, a fresh-clone check), for example `make install PREFIX=/tmp/apps`.
PREFIX ?= /Applications
install: all
	@mkdir -p "$(PREFIX)"
	rm -rf "$(PREFIX)/$(APP_NAME)"
	cp -R $(BUILT) "$(PREFIX)/$(APP_NAME)"
	@# the whole bundle signed ad hoc, as `make dist` signs it (the build leaves only the linker's signature on each
	@# binary, which `codesign --verify` reports as unsealed); no Apple developer identity
	codesign --force --deep --sign - "$(PREFIX)/$(APP_NAME)"
	codesign --verify --deep --strict "$(PREFIX)/$(APP_NAME)"
	@echo "Installed $(PREFIX)/$(APP_NAME). Open it instead of pressing Play in Steam."

# Release file: just the app, zipped (a .app is a folder, so it has to be zipped to be attached
# to a release). It is signed ad hoc (no Apple developer identity), so it is not notarized:
# after downloading, macOS asks the user to confirm opening it (README, "Install").
VERSION := $(shell sed -n 's/^let appVersion = "\(.*\)"/\1/p' src/launcher/Core.swift)
STAGE := dist/stage
LICENSES = "$(STAGE)/$(APP_NAME)/Contents/Resources/licenses"
dist: all
	rm -rf dist && mkdir -p $(STAGE)
	cp -R $(BUILT) "$(STAGE)/$(APP_NAME)"
	mkdir -p $(LICENSES)
	cp LICENSE $(LICENSES)/Dota2Launcher-LICENSE.txt
	cp THIRD_PARTY_NOTICES.md $(LICENSES)/
	cp $(FOZ)/LICENSE $(LICENSES)/Fossilize-LICENSE.txt
	cp $(FOZ)/miniz/LICENSE $(LICENSES)/miniz-LICENSE.txt
	cp $(FOZ)/rapidjson/license.txt $(LICENSES)/rapidjson-license.txt
	cp $(FOZ)/cli/volk/LICENSE.md $(LICENSES)/volk-LICENSE.md
	cp $(FOZ)/cli/SPIRV-Headers/LICENSE $(LICENSES)/SPIRV-Headers-LICENSE.txt
	@# The Vulkan headers in Fossilize carry no licence file, only "SPDX-License-Identifier: Apache-2.0 OR MIT"; they
	@# are used under MIT: their copyright line, then the MIT text (Fossilize's, without its own copyright line).
	{ grep -m1 'Copyright' $(FOZ)/khronos/vulkan/vulkan_core.h | sed 's/^\*\* *//'; \
		echo "SPDX-License-Identifier: Apache-2.0 OR MIT (used here under the MIT licence below)"; \
		sed '1{/Copyright/d;}' $(FOZ)/LICENSE; } > $(LICENSES)/Vulkan-Headers-LICENSE.txt
	@# Intel port: the experimental KosmicKrisp driver and text libraries are never in this app
	test ! -e "$(STAGE)/$(APP_NAME)/Contents/Helpers/kosmickrisp" && test ! -e "$(STAGE)/$(APP_NAME)/Contents/Helpers/textlibs" \
		&& test ! -e "$(STAGE)/$(APP_NAME)/Contents/Helpers/game-launch"
	cp vendor/vrf/LICENSE $(LICENSES)/ValveResourceFormat-LICENSE.txt
	cp vendor/vrf/THIRD_PARTY_NOTICES.txt $(LICENSES)/ValveResourceFormat-THIRD_PARTY_NOTICES.txt
	cp vendor/vrf/SHA256SUMS $(LICENSES)/ValveResourceFormat-build-SHA256SUMS.txt
	@bad="$$(find "$(STAGE)/$(APP_NAME)" -type f ! -path '*/Helpers/vrf/*' -exec grep -lF -e "$(CURDIR)" -e "$(HOME)/" {} +)"; \
		test -z "$$bad" || { echo "dist: the build path or home folder is in: $$bad (make distclean, then make dist)" >&2; exit 1; }
	codesign --force --deep --sign - "$(STAGE)/$(APP_NAME)"
	codesign --verify --deep --strict "$(STAGE)/$(APP_NAME)"
	ditto -c -k --norsrc --noextattr --keepParent "$(STAGE)/$(APP_NAME)" dist/$(ZIP_NAME)-$(VERSION).zip
	(cd dist && shasum -a 256 $(ZIP_NAME)-$(VERSION).zip > $(ZIP_NAME)-$(VERSION).zip.sha256)
	rm -rf $(STAGE)
	@ls -l dist

vcsexport:
	$(MAKE) -C src vcsexport
# Intel port: no `make kosmickrisp` or `make textlibs`. Both options load code into the game, and this port uses only the
# default mode (nothing loaded into the game, no game program changed).
kosmickrisp textlibs:
	@echo "$@: not part of the Intel port (it uses only the default mode)" >&2; exit 1
experiments: deps
	$(MAKE) -C src/capture-hook
	$(MAKE) -C src bin/fozmodules
	$(MAKE) -C experiments
clean:
	rm -rf dist
	$(MAKE) -C src/capture-hook clean
	$(MAKE) -C src clean
	$(MAKE) -C experiments clean
	$(MAKE) -C experiments/misslog clean
	find experiments -name __pycache__ -type d -prune -exec rm -r {} +
# Also what `make` fetched or patched: the Fossilize build and working tree, the ValveResourceFormat CLI and the
# KosmicKrisp driver's sources and build (make kosmickrisp) and the text libraries' (make textlibs).
distclean: clean
	rm -rf vendor/Fossilize/build-x86_64
	rm -rf vendor/vrf vendor/vrf-src
	rm -rf vendor/kosmickrisp
	rm -rf vendor/textlibs
	git -C vendor/Fossilize checkout -- .
.PHONY: all deps vrf install dist vcsexport kosmickrisp textlibs experiments clean distclean
