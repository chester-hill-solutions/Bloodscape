# Source this before running `rea` against native targets.
export GHIDRA_INSTALL_DIR="$HOME/tools/ghidra_12.1.4_PUBLIC"
export JAVA_HOME="$HOME/tools/jdk21/Contents/Home"
export PATH="$JAVA_HOME/bin:$PATH"
export REA_GHIDRA_STARTUP_TIMEOUT_MS=3600000   # allow long auto-analysis
export GHIDRA_HEADLESS_MAXMEM=8G               # default is 2G; too small for a 78 MB binary
