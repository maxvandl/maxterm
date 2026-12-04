# Common tasks. `make help` lists them.
# ARCH selects the app/dmg architecture: arm64, x86_64 (or intel), universal; empty = this Mac's.
ARCH ?=

.PHONY: help build test run app dmg app-intel dmg-intel app-universal dmg-universal release icon clean

help:            ## List the targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'
	@echo "  ARCH=…         arm64 | x86_64 | intel | universal, e.g. make dmg ARCH=universal"

build:           ## Debug build
	swift build

test:            ## Run the test suite
	swift test

run:             ## Run the debug build
	swift run MaxTerm

app:             ## Build dist/MaxTerm.app (release, signed ad-hoc)
	ARCH=$(ARCH) scripts/bundle.sh

dmg:             ## Build dist/MaxTerm.dmg (dist/MaxTerm-<arch>.dmg with ARCH)
	ARCH=$(ARCH) scripts/dmg.sh

app-intel:       ## Build dist/MaxTerm.app for Intel Macs (x86_64)
	ARCH=x86_64 scripts/bundle.sh

dmg-intel:       ## Build dist/MaxTerm-x86_64.dmg for Intel Macs
	ARCH=x86_64 scripts/dmg.sh

app-universal:   ## Build dist/MaxTerm.app for Intel and Apple Silicon
	ARCH=universal scripts/bundle.sh

dmg-universal:   ## Build dist/MaxTerm-universal.dmg for Intel and Apple Silicon
	ARCH=universal scripts/dmg.sh

release:         ## Test, build the DMGs, tag, publish the GitHub Release, update the cask: VERSION=1.2.3 make release
	scripts/release.sh $(VERSION)

icon:            ## Re-render Sources/MaxTerm/Resources/AppIcon.png
	swift scripts/make-icon.swift Sources/MaxTerm/Resources/AppIcon.png

clean:           ## Remove build output
	rm -rf .build dist
