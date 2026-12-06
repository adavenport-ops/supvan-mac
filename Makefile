.PHONY: build test golden app simulate linux-test clean

build:
	swift build

test:
	swift test

golden:
	swift test --filter GoldenE11Tests

simulate:
	swift run e11print test-pattern --simulate

app:
	scripts/build-app.sh

linux-test:
	docker run --rm -v "$(CURDIR)":/src -w /src swift:6.2-noble swift test --build-path /tmp/build

clean:
	rm -rf .build dist
