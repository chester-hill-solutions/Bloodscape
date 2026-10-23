## error

Analysis failed

## code

provider_unavailable

## category

unavailable

## message

The selected analysis provider is unavailable. Review the reported local diagnostics or run `rea doctor`, then retry.

## retryable

true

## remediation

| Key    | Value                                                                                                                 |
|--------|-----------------------------------------------------------------------------------------------------------------------|
| action | The selected analysis provider is unavailable. Review the reported local diagnostics or run `rea doctor`, then retry. |

## details.operation

read_binary_inventory_summary

## details.selection_reason

provider_unavailable

## details.requested_provider_id

auto

## details.candidate_ids

ghidra,hopper,ida,kuna

## details.rejections

| provider_id | code                      | reason                                                                                                                                               | diagnostics     |
|-------------|---------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------|-----------------|
| ghidra      | not_configured            | Set GHIDRA_INSTALL_DIR to an extracted Ghidra 12.1.x release directory.                                                                              | [object Object] |
| ghidra      | architecture_unsupported  | Ghidra v1 cannot enforce the selected architecture when importing a universal Mach-O; analyze a thinned Mach-O slice instead.                        | [object Object] |
| hopper      | executable_missing        | Hopper launcher is missing or not executable: /Applications/Hopper Disassembler.app/Contents/MacOS/hopper                                            | [object Object] |
| ida         | not_configured            | Set REA_IDA_MCP_CONFIG to an upstream IDA MCP JSON registration; see docs/ida-provider.md.                                                           | [object Object] |
| kuna        | not_configured            | Set REA_KUNA_COMMAND to the absolute path of a caller-supplied kuna executable (verified with 1.833). REA does not download, install or update Kuna. | [object Object] |
| kuna        | target_format_unsupported | REA's Kuna provider has no verified universal Mach-O slice selection yet; open a thin slice or use another provider.                                 | [object Object] |
