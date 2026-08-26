.PHONY: build test lint conformance verify

build:
	./Scripts/build.sh

test:
	./Scripts/test.sh

lint:
	./Scripts/lint.sh

conformance:
	./Scripts/conformance.sh

verify:
	./Scripts/verify.sh
