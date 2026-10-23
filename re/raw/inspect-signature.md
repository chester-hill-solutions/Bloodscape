## evidence_id

ev_e84be63e8245eac7c580083b49cb839abb1742dfc9bdfb169157f9c541f2006d

## subject.name

Arc

## subject.digest

| Key    | Value                                                            |
|--------|------------------------------------------------------------------|
| sha256 | 17871fb35bc223d7e083ecead3a7c5b1df0f70f2244a451c6f16d54921f22fd4 |

## subject.local_path

/Applications/Arc.app/Contents/MacOS/Arc

## subject.format

mach-o-universal

## subject.architecture

arm64

## provider

| Key     | Value                             |
|---------|-----------------------------------|
| id      | native-macos                      |
| name    | macOS native inspection utilities |
| version | null                              |

## analysis_profile

null

## predicate_type

rea.analysis

## operation

inspect_signature

## parameters

| Key | Value |
|-----|-------|


## raw_result

null

## normalized_result.signed

true

## normalized_result.identifier

company.thebrowser.Browser

## normalized_result.team_identifier

S6N382Y83G

## normalized_result.format

Mach-O universal (x86_64 arm64)

## normalized_result.cdhashes

e27d1b63d1e86d337a14b7fb8aaba70fcfda85a4

## normalized_result.hash_algorithms

sha256

## normalized_result.authorities

Developer ID Application: The Browser Company of New York Inc. (S6N382Y83G),Developer ID Certification Authority,Apple Root CA

## normalized_result.designated_requirement

anchor apple generic and identifier "company.thebrowser.Browser" and (certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */ or certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = S6N382Y83G)

## normalized_result.entitlements.com.apple.application-identifier

S6N382Y83G.company.thebrowser.Browser

## normalized_result.entitlements.com.apple.developer.aps-environment

production

## normalized_result.entitlements.com.apple.developer.associated-domains

webcredentials:arc.net

## normalized_result.entitlements.com.apple.developer.icloud-container-environment

Production

## normalized_result.entitlements.com.apple.developer.icloud-container-identifiers

iCloud.net.arc.sidebar

## normalized_result.entitlements.com.apple.developer.icloud-services

CloudKit

## normalized_result.entitlements.com.apple.developer.team-identifier

S6N382Y83G

## normalized_result.entitlements.com.apple.developer.web-browser.public-key-credential

true

## normalized_result.entitlements.com.apple.security.device.audio-input

true

## normalized_result.entitlements.com.apple.security.device.camera

true

## normalized_result.entitlements.com.apple.security.personal-information.location

true

## normalized_result.entitlements.keychain-access-groups

S6N382Y83G.company.thebrowser.browser.webauthn,S6N382Y83G.company.thebrowser.browser.auth

## normalized_result.timestamp

Jul 24, 2026 at 6:57:06 PM

## normalized_result.hardened_runtime

true

## normalized_result.provenance

| tool     | command                                          | tool_version | version_reason                                                                                                                         | executable_sha256                                                | exit            | stdout_bytes | stderr_bytes |
|----------|--------------------------------------------------|--------------|----------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------|-----------------|--------------|--------------|
| codesign | /usr/bin/codesign,-d,--verbose=4,$ARTIFACT       |              | Tool exposes no uniform stable version flag; executable SHA-256 is a prelaunch file sample and does not prove atomic OS image binding. | 4b626265e5d912c405d2f30728fffb089a7f01062b84b2c427a393f8fe2cb9fa | [object Object] | 0            | 1051         |
| codesign | /usr/bin/codesign,-d,-r-,$ARTIFACT               |              | Tool exposes no uniform stable version flag; executable SHA-256 is a prelaunch file sample and does not prove atomic OS image binding. | 4b626265e5d912c405d2f30728fffb089a7f01062b84b2c427a393f8fe2cb9fa | [object Object] | 322          | 93           |
| codesign | /usr/bin/codesign,-d,--entitlements,:-,$ARTIFACT |              | Tool exposes no uniform stable version flag; executable SHA-256 is a prelaunch file sample and does not prove atomic OS image binding. | 4b626265e5d912c405d2f30728fffb089a7f01062b84b2c427a393f8fe2cb9fa | [object Object] | 1227         | 181          |

## normalized_result.limitations

Entitlements and designated requirements require separate bounded commands.,Inspected a digest-verified Mach-O byte snapshot; filesystem-bound signing context and trust validation are not examined.

## confidence

observed

## authority

shipped-artifact

## environment

null

## limitations

Entitlements and designated requirements require separate bounded commands.,Inspected a digest-verified Mach-O byte snapshot; filesystem-bound signing context and trust validation are not examined.

## relationship_coverage

null

## locations



## evidence_links

