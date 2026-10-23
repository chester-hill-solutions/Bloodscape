## evidence_id

ev_6d743891b88a97cc9738ac98feb64f8f7641c61c9bd3d0f32951ca1ba6d87b6c

## subject.name

DockTilePlugIn.arm64

## subject.digest

| Key    | Value                                                            |
|--------|------------------------------------------------------------------|
| sha256 | 54ad66ee84985e73d46d4eef1a25a45221ea85ea00b6a21a3ed41c43245ad254 |

## subject.local_path

/Users/ladmin/WebProjects/crab-browser/re/thin/DockTilePlugIn.arm64

## subject.format

mach-o

## subject.architecture

arm64

## provider

| Key     | Value                               |
|---------|-------------------------------------|
| id      | rea-workflow                        |
| name    | REA composed investigation workflow |
| version | 1                                   |

## analysis_profile.provider

| Key     | Value                               |
|---------|-------------------------------------|
| id      | rea-workflow                        |
| name    | REA composed investigation workflow |
| version | 1                                   |

## analysis_profile.parameters.upstream_analysis_profile.provider

| Key     | Value  |
|---------|--------|
| id      | ghidra |
| name    | Ghidra |
| version | 12.1.4 |

## analysis_profile.parameters.upstream_analysis_profile.parameters.target_kind

executable

## analysis_profile.parameters.upstream_analysis_profile.parameters.target_format

mach-o

## analysis_profile.parameters.upstream_analysis_profile.parameters.architecture

arm64

## analysis_profile.parameters.upstream_analysis_profile.parameters.available_architectures

arm64

## analysis_profile.parameters.upstream_analysis_profile.parameters.import_mode

ephemeral-source-immutable

## analysis_profile.parameters.upstream_analysis_profile.parameters.annotation_policy

atomic-function-entry-metadata-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.load_image_observations

source-mappings-entry-context-v2

## analysis_profile.parameters.upstream_analysis_profile.parameters.function_body_evidence

complete-inclusive-ranges-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.function_references

complete-body-and-entry-reference-manager-v2

## analysis_profile.parameters.upstream_analysis_profile.parameters.call_relationship_coverage

function-body-call-coverage-v5

## analysis_profile.parameters.upstream_analysis_profile.parameters.function_dossier_coverage

observed-facets-and-call-relationships-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.string_inventory_evidence

defined-data-coverage-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.location_resolution

explicit-address-exact-entry-symbol-first-v3

## analysis_profile.parameters.upstream_analysis_profile.parameters.procedure_file_offset_resolution

address-first-unique-target-source-mapping-v2

## analysis_profile.parameters.upstream_analysis_profile.parameters.instruction_flow_evidence

decoded-return-pcode-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.instruction_references

exact-address-incoming-without-synthetic-entry-v2

## analysis_profile.parameters.upstream_analysis_profile.parameters.function_boundary_observations

ghidra-function-boundary-limitations-v4

## analysis_profile.parameters.upstream_analysis_profile.parameters.no_return_repair

returning-imports-decoded-return-v2

## analysis_profile.parameters.upstream_analysis_profile.parameters.process_launch

inspected-jvm-launch-support-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.jump_table_evidence

typed-case-default-blocks-v1

## analysis_profile.parameters.upstream_analysis_profile.parameters.decompiler_jump_loads

true

## analysis_profile.parameters.upstream_analysis_profile.parameters.loader

auto-from-header

## analysis_profile.parameters.upstream_analysis_profile.parameters.language_id

auto-from-header

## analysis_profile.parameters.upstream_analysis_profile.parameters.compiler_spec_id

auto-default

## analysis_profile.parameters.upstream_analysis_profile.parameters.analyzer_preset

ghidra-default

## analysis_profile.parameters.upstream_analysis_profile.digest

3fc72c9b4b78498fb992b938f8f3389dc670244a293c1d40abf5e1d10162ed3b

## analysis_profile.parameters.source_limitations

provider-operation-caveats-v1

## analysis_profile.parameters.workflow_revision

4

## analysis_profile.digest

2716b5c5fe7f147eb3160e61f6b491a21aa527277b9914c8cd73f1d15513182c

## predicate_type

rea.analysis

## operation

binary_overview

## parameters

| Key | Value |
|-----|-------|


## raw_result

null

## normalized_result.document

target-54ad66ee8498.arm64

## normalized_result.image_base

0x0

## normalized_result.segments

| name             | start   | end     | length | image_base | address_space |
|------------------|---------|---------|--------|------------|---------------|
| __TEXT           | 0x0     | 0x12e0  | 4832   | 0x0        | ram           |
| __text           | 0x12e0  | 0x64a4  | 20932  | 0x0        | ram           |
| __stubs          | 0x64a4  | 0x6930  | 1164   | 0x0        | ram           |
| __objc_methlist  | 0x6930  | 0x6af0  | 448    | 0x0        | ram           |
| __const          | 0x6af0  | 0x6dd0  | 736    | 0x0        | ram           |
| __cstring        | 0x6dd0  | 0x77a0  | 2512   | 0x0        | ram           |
| __objc_methname  | 0x77a0  | 0x7a2a  | 650    | 0x0        | ram           |
| __swift5_typeref | 0x7a2a  | 0x7b44  | 282    | 0x0        | ram           |
| __swift5_capture | 0x7b44  | 0x7b70  | 44     | 0x0        | ram           |
| __swift5_reflstr | 0x7b70  | 0x7c2c  | 188    | 0x0        | ram           |
| __swift5_assocty | 0x7c2c  | 0x7c74  | 72     | 0x0        | ram           |
| __constg_swiftt  | 0x7c74  | 0x7da4  | 304    | 0x0        | ram           |
| __swift5_fieldmd | 0x7da4  | 0x7ea0  | 252    | 0x0        | ram           |
| __swift5_proto   | 0x7ea0  | 0x7ec0  | 32     | 0x0        | ram           |
| __swift5_types   | 0x7ec0  | 0x7ed4  | 20     | 0x0        | ram           |
| __swift5_protos  | 0x7ed4  | 0x7ed8  | 4      | 0x0        | ram           |
| __unwind_info    | 0x7ed8  | 0x80a8  | 464    | 0x0        | ram           |
| __eh_frame       | 0x80a8  | 0xc000  | 16216  | 0x0        | ram           |
| __got            | 0xc000  | 0xc388  | 904    | 0x0        | ram           |
| __const          | 0xc388  | 0xc630  | 680    | 0x0        | ram           |
| __objc_classlist | 0xc630  | 0xc648  | 24     | 0x0        | ram           |
| __objc_protolist | 0xc648  | 0xc658  | 16     | 0x0        | ram           |
| __objc_imageinfo | 0xc658  | 0xc660  | 8      | 0x0        | ram           |
| __DATA_CONST     | 0xc660  | 0x10000 | 14752  | 0x0        | ram           |
| __objc_const     | 0x10000 | 0x103a0 | 928    | 0x0        | ram           |
| __objc_selrefs   | 0x103a0 | 0x10500 | 352    | 0x0        | ram           |
| __objc_protorefs | 0x10500 | 0x10510 | 16     | 0x0        | ram           |
| __objc_classrefs | 0x10510 | 0x10538 | 40     | 0x0        | ram           |
| __objc_data      | 0x10538 | 0x10608 | 208    | 0x0        | ram           |
| __data           | 0x10608 | 0x10981 | 889    | 0x0        | ram           |
| __DATA           | 0x10981 | 0x10988 | 7      | 0x0        | ram           |
| __s_async_hook   | 0x10988 | 0x10b18 | 400    | 0x0        | ram           |
| __swift56_hooks  | 0x10b18 | 0x10bc8 | 176    | 0x0        | ram           |
| __common         | 0x10bc8 | 0x10be0 | 24     | 0x0        | ram           |
| __bss            | 0x10be0 | 0x14000 | 13344  | 0x0        | ram           |
| __LINKEDIT       | 0x14000 | 0x1b470 | 29808  | 0x0        | ram           |
| __LINKEDIT       | 0x1b470 | 0x1c000 | 2960   | 0x0        | ram           |
| EXTERNAL         | 0x1c000 | 0x1ded0 | 7888   | 0x0        | ram           |

## normalized_result.segment_count

38

## normalized_result.procedure_count

481

## normalized_result.string_count

817

## confidence

derived

## authority

shipped-artifact

## environment

null

## limitations

Derived by an REA composed workflow.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: Cancelling an active Ghidra request terminates its ephemeral database and discards session annotations. The selected target remains open; the next provider query imports the original artifact again.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: Counts use the complete defined-string inventory and the same local/external function inventory as list_strings and list_procedures. They do not establish discovery of undefined strings or unidentified functions.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: Default-space addresses use lowercase 0x-prefixed hexadecimal; other address spaces use <percent-encoded-space>:0x<hex>.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: Memory-block end addresses are exclusive; segment lengths use those observed address coordinates.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: Only Ghidra-defined string Data is observed; packed or undefined string bytes may be absent. Completeness applies to that inventory, and an empty search does not establish that text is absent from the artifact. If an address is known, use read_bytes and xrefs to inspect bytes and references.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: The imported Program and temporary project are ephemeral and deleted on close. Annotation operations edit session database metadata; original executable bytes are never written.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: The session serves operations only after Ghidra reports default auto-analysis complete; incomplete analysis does not expose partial results.,Ghidra (ghidra 12.1.4) read_binary_inventory_summary: macOS sessions require a matching executable Ghidra native decompiler; REA checks for it but does not build native components or change Gatekeeper quarantine state.

## relationship_coverage

null

## locations



## evidence_links

