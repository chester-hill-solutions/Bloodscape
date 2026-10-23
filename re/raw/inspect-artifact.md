## evidence_id

ev_24ae3fd91bd1eafc1ba3423ba725954655e4f7915932ceb69f5509c1a1610a6d

## subject.name

Arc.app

## subject.digest

| Key    | Value                                                            |
|--------|------------------------------------------------------------------|
| sha256 | e95736df13d97f03c7fa02603d02d526491c3692a797534893365c35666125af |

## subject.local_path

/Applications/Arc.app

## subject.format

directory

## subject.architecture

null

## provider

| Key     | Value                            |
|---------|----------------------------------|
| id      | rea-artifact-graph               |
| name    | REA safe artifact graph provider |
| version | 1                                |

## analysis_profile

null

## predicate_type

rea.analysis

## operation

inspect_artifact

## parameters

| Key              | Value |
|------------------|-------|
| integrity_policy | fail  |

## raw_result

null

## normalized_result.inspection_id

ai_e45ce33e959e12fb5f58a02ad07df469505c5a965c2e61845bc54538b90d1e0d

## normalized_result.subject

| Key              | Value                                                                |
|------------------|----------------------------------------------------------------------|
| manifest_id      | agm_f740910e9d8ba04a307d12d7fe97fe21ab17dcfaaaf783d8c7bb21f1ffb5c220 |
| root_artifact_id | art_ae3047878e02c4556f32c76b3a871ccd644bceb05b3ee2684252662289f680b2 |
| root_sha256      | e95736df13d97f03c7fa02603d02d526491c3692a797534893365c35666125af     |
| root_format      | directory                                                            |

## normalized_result.substeps

| substep_id                                                           | operation          | status    | evidence_id                                                         | evidence        |
|----------------------------------------------------------------------|--------------------|-----------|---------------------------------------------------------------------|-----------------|
| ais_43874efa5bbad07bec2e7ac513db46ff9777762555f38cbf45c85eb82793dbe6 | inventory_artifact | completed | ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61 | [object Object] |

## normalized_result.observations

| observation_id                                                       | kind          | subject                                                              | value           | evidence_id                                                         |
|----------------------------------------------------------------------|---------------|----------------------------------------------------------------------|-----------------|---------------------------------------------------------------------|
| aio_20fad94335ab202d58d260395ffdf73052ff0eaf0e75ddc569434401e0072e90 | root-manifest | art_ae3047878e02c4556f32c76b3a871ccd644bceb05b3ee2684252662289f680b2 | [object Object] | ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61 |

## normalized_result.hypotheses



## normalized_result.contradictions



## normalized_result.unexplored_branches

| branch_id                                                            | reason                            | detail                                                                              | next_probe      | evidence_id                                                         |
|----------------------------------------------------------------------|-----------------------------------|-------------------------------------------------------------------------------------|-----------------|---------------------------------------------------------------------|
| aib_15d7d9959bf382f94aaa4e8717ec2a82de8a01fe4858a9a72b9292b227b8f46e | format-specific-analysis-required | analyze_javascript_application was not run by provider-neutral artifact inspection. | [object Object] | ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61 |
| aib_8cf214e75f05a641addc633d2c89b8c378282b02eb7100b03b8ad7b48080f239 | format-specific-analysis-required | open_binary was not run by provider-neutral artifact inspection.                    | [object Object] | ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61 |
| aib_1ce6293cfdcecff5ef0f88dd480437cbb61dcab348e54e2f3bd9e18839f0cef5 | format-specific-analysis-required | inspect_plist was not run by provider-neutral artifact inspection.                  | [object Object] | ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61 |

## normalized_result.next_probes

| operation                      | rationale                                                                                            | authority                |
|--------------------------------|------------------------------------------------------------------------------------------------------|--------------------------|
| analyze_javascript_application | Recover bounded JavaScript modules, source maps, Electron boundaries, and application relationships. | ast-static-analysis      |
| open_binary                    | Bind one deep native provider before function-level analysis.                                        | native-analysis-provider |
| inspect_plist                  | Parse property-list values without executing the artifact.                                           | artifact-bytes           |

## normalized_result.coverage

| Key                          | Value                    |
|------------------------------|--------------------------|
| status                       | complete-within-substeps |
| substeps_completed           | 1                        |
| observations_retained        | 1                        |
| observations_omitted         | 0                        |
| hypotheses_retained          | 0                        |
| hypotheses_omitted           | 0                        |
| unexplored_branches_retained | 3                        |
| unexplored_branches_omitted  | 0                        |
| next_probes_retained         | 3                        |
| next_probes_omitted          | 0                        |

## normalized_result.evidence_links

ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61

## normalized_result.limitations

Inspection derives bounded static hypotheses and next probes; it does not execute the artifact or claim format-specific semantics.

## confidence

observed

## authority

shipped-artifact

## environment

null

## limitations

Inspection derives bounded static hypotheses and next probes; it does not execute the artifact or claim format-specific semantics.

## relationship_coverage

null

## locations



## evidence_links

ev_56a19213641bee1611ea7bc2ad7adfdfd6a157b2e92e00c5da17047bfc8c1b61
