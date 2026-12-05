.PHONY: all build test release clean

all: build

build:
	./scripts/build-app.sh

test:
	./tests/run-selftest.sh

# Signed, notarized, stapled DMG + ZIP. Needs CODESIGN_IDENTITY (or "auto") and NOTARY_PROFILE.
release:
	./scripts/release.sh

clean:
	rm -rf build tests/build
