.PHONY: build test lint conformance platform-probes verify

build:
	./Scripts/build.sh

test:
	./Scripts/test.sh

lint:
	./Scripts/lint.sh

conformance:
	./Scripts/conformance.sh

platform-probes:
	./Scripts/platform-probes.sh

verify:
	./Scripts/verify.sh
