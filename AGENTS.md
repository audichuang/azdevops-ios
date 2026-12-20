# Bluedeck (Azure DevOps client, native SwiftUI)

iPhone + iPad client for cloud Azure DevOps, PAT sign-in only. Rewrite of the Flutter app PurpleSoftSrl/azure_devops_app (MIT); don't push anything upstream. Display name is Bluedeck; the Xcode project, scheme and bundle id keep the old AzDevOps name.

## Build and check
- `xcodegen generate` first: the .xcodeproj is generated, not committed.
- `App/Resources/Renderer` is built from `web/` (`cd web && npm install && node build.mjs`) and committed so Xcode needs no npm. Rebuild and commit it after any change in `web/src`.
- Kit tests: `cd Packages/AzDevOpsKit && heavy -- swift test`. App tests: `xcodebuild test -scheme AzDevOps -only-testing:AzDevOpsTests` (wrap in `heavy --`).
- UI changes are checked by driving the simulator: `axe` (describe-ui / tap / type / screenshot) plus the launch arguments below. Simulator names start with `AzDevOps-`; only use those.

## Design
- `DESIGN.md` describes the visual language (colour meaning, type, radii, components). Read it before changing how a screen looks.

## Launch arguments (App/Sources)
- `-demo`: all data from `DemoTransport`, writes do nothing.
- Live account without the login screen: `SIMCTL_CHILD_AZ_DEBUG_ORG=<org> SIMCTL_CHILD_AZ_DEBUG_PAT=<pat> xcrun simctl launch …`; never put the PAT in argv or a file.
- Deep links for screenshots: `-tab`, `-openPR`, `-prTab`, `-openRepo`, `-openPath`, `-openBranch`, `-openWorkItem`, `-openProject`, `-openCard`, `-scrollBottom`, `-debugWidth <pt>` (340 = iPhone-width, 688 = iPad half split).

## Hard rules
- Never write `/multilineFieldsFormat` on an existing work item: HTML → Markdown is one-way. Setting Markdown when creating a new item is fine.
- Every work item field PATCH carries `PatchOp.test(rev:)` so concurrent edits fail instead of overwriting.
- The PAT is only sent to hosts that pass `AzureClient.isAzureHost`.
- Test write operations only in the throwaway org (name and PAT: 1Password Agent vault, item azure-devops-test-pat), never a company org.
- iPad layout is one fixed sidebar plus at most one content column; a deeper level expands inside the sidebar, never as a third column (the user rejected stacked columns).

## Release
- TestFlight: ASC app 6849569680, internal group 自己. `BUILD_NUMBER=<tf next-build --app 6849569680> heavy -- ./scripts/testflight.sh`, then `tf verify`; it usually stops at step 4 and needs `tf distribute` once.
- Shipping to the internal group needs no extra approval; external TestFlight review or App Store needs the user first.
