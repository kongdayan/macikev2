SHELL := /bin/sh

.PHONY: check test

check:
	sh -n bin/macikev2 lib/macikev2.sh scripts/*.sh tests/*.sh
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck -x bin/macikev2 lib/macikev2.sh scripts/*.sh tests/*.sh; else echo "shellcheck not installed; syntax check passed"; fi

test:
	./tests/test_cli.sh
	./tests/test_network.sh
