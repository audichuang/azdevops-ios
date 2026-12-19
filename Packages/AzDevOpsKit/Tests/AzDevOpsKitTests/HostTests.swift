import Testing
@testable import AzDevOpsKit

@Test func onlyAzureHostsGetThePAT() {
    #expect(AzureClient.isAzureHost("dev.azure.com"))
    #expect(AzureClient.isAzureHost("vssps.dev.azure.com"))
    #expect(AzureClient.isAzureHost("contoso.visualstudio.com"))
    #expect(!AzureClient.isAzureHost("evil-visualstudio.com"))
    #expect(!AzureClient.isAzureHost("evildev.azure.com"))
    #expect(!AzureClient.isAzureHost("dev.azure.com.evil.example"))
}
