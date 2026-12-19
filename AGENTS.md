# Az DevOps (native SwiftUI)

SwiftUI rewrite of the Flutter app PurpleSoftSrl/azure_devops_app (MIT). Cloud Azure DevOps only, PAT only.

- Generate the project: `xcodegen generate` (the .xcodeproj is not committed).
- `App/Resources/Renderer` is built from `web/` with `cd web && npm install && node build.mjs`. It is committed so Xcode builds need no npm. Rebuild and commit it after any change in `web/src`.
- Demo mode: launch with `-demo`. All data comes from `DemoTransport` and writes are no-ops. Screenshot hooks: `-openPR <id>`, `-scrollBottom`.
- Kit tests: `cd Packages/AzDevOpsKit && heavy -- swift test`.
- TestFlight: ASC app 6849569680, bundle com.audichuang.azdevops, team 37HFR5V2JJ, internal group 自己. Build number from `tf next-build --app 6849569680`; marketing version must stay above 3.9.0.
- Never write `/multilineFieldsFormat` on a work item: converting a field from HTML to Markdown is one-way. Save fields in the format they already have.
- Test write operations only against a throwaway org, never a company org.
