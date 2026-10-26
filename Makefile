# Common tasks. `make help` lists them.
.PHONY: help build test run app dmg icon clean

help:            ## List the targets
	@grep -E '^[a-z]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

build:           ## Debug build
	swift build

test:            ## Run the test suite
	swift test

run:             ## Run the debug build
	swift run MaxTerm

app:             ## Build dist/MaxTerm.app (release, signed ad-hoc)
	scripts/bundle.sh

dmg:             ## Build dist/MaxTerm.dmg
	scripts/dmg.sh

icon:            ## Re-render Sources/MaxTerm/Resources/AppIcon.png
	swift scripts/make-icon.swift Sources/MaxTerm/Resources/AppIcon.png

clean:           ## Remove build output
	rm -rf .build dist
