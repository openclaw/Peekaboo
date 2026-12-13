import Foundation
import PeekabooCore

typealias Configuration = PeekabooCore.Configuration

@MainActor
final class ConfigurationManager: @unchecked Sendable {
    static let shared = ConfigurationManager()

    private let coreManager = PeekabooCore.ConfigurationManager.shared

    private init() {}

    static var baseDir: String {
        PeekabooCore.ConfigurationManager.baseDir
    }

    static var configPath: String {
        PeekabooCore.ConfigurationManager.configPath
    }

    static var credentialsPath: String {
        PeekabooCore.ConfigurationManager.credentialsPath
    }

    func loadConfiguration() -> Configuration? {
        self.coreManager.loadConfiguration()
    }

    func getConfiguration() -> Configuration? {
        self.coreManager.getConfiguration()
    }

    func stripJSONComments(from json: String) -> String {
        self.coreManager.stripJSONComments(from: json)
    }

    func expandEnvironmentVariables(in text: String) -> String {
        self.coreManager.expandEnvironmentVariables(in: text)
    }

    func getAIProviders(cliValue: String? = nil) -> String {
        self.coreManager.getAIProviders(cliValue: cliValue)
    }

    func getOpenAIAPIKey() -> String? {
        self.coreManager.getOpenAIAPIKey()
    }

    func getOllamaBaseURL() -> String {
        self.coreManager.getOllamaBaseURL()
    }

    func getDefaultSavePath(cliValue: String? = nil) -> String {
        self.coreManager.getDefaultSavePath(cliValue: cliValue)
    }

    func getLogLevel() -> String {
        self.coreManager.getLogLevel()
    }

    func getLogPath() -> String {
        self.coreManager.getLogPath()
    }

    func createDefaultConfiguration() throws {
        try self.coreManager.createDefaultConfiguration()
    }

    func setCredential(key: String, value: String) throws {
        try self.coreManager.setCredential(key: key, value: value)
    }

    func getValue<T>(
        cliValue: T?,
        envVar: String?,
        configValue: T?,
        defaultValue: T
    ) -> T {
        self.coreManager.getValue(
            cliValue: cliValue,
            envVar: envVar,
            configValue: configValue,
            defaultValue: defaultValue
        )
    }

    func addCustomProvider(_ provider: Configuration.CustomProvider, id: String) throws {
        try self.coreManager.addCustomProvider(provider, id: id)
    }

    func removeCustomProvider(id: String) throws {
        try self.coreManager.removeCustomProvider(id: id)
    }

    func getCustomProvider(id: String) -> Configuration.CustomProvider? {
        self.coreManager.getCustomProvider(id: id)
    }

    func listCustomProviders() -> [String: Configuration.CustomProvider] {
        self.coreManager.listCustomProviders()
    }

    func testCustomProvider(id: String) async -> (success: Bool, error: String?) {
        await self.coreManager.testCustomProvider(id: id)
    }

    func discoverModelsForCustomProvider(id: String) async -> (models: [String], error: String?) {
        await self.coreManager.discoverModelsForCustomProvider(id: id)
    }
}
