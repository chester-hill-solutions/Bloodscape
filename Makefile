# Build the platform's WebKit browser. Keep Linux artifacts separate from
# plain Cargo builds, which can produce a different engine under the same name.
.PHONY: webkit
webkit:
ifeq ($(shell uname -s),Darwin)
	blood build crab.app.main -o ./crab
else ifeq ($(shell uname -s),Linux)
	cargo build --manifest-path rust/Cargo.toml --locked --release \
		--target-dir dist/wpe -p crab-headless -p crab-mcp --features crab-headless/wpe
	dist/wpe/release/crab-headless --help | grep -F 'crab-headless (Linux WPE,'
else
	$(error CrabScape requires macOS or Linux)
endif
