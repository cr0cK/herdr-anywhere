.PHONY: check format lint test

check: format lint test

format:
	cd app && dart format --output=none --set-exit-if-changed lib test

lint:
	cd app && flutter analyze --fatal-infos

test:
	cd app && flutter test
