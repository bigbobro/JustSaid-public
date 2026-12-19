import Foundation

public enum PostMeetingTranscriptionMode: String, Equatable, Sendable {
  case liveTranscript
  case cloudBatch
}

public enum CloudTranscriptionReadiness: Equatable, Sendable {
  case ready
  case missing([ProviderRuntimeConfigurationError])
  case credentialsUnconfirmed
}

struct VolcengineBatchRequirements: Equatable {
  let appID: String
  let resourceID: String
  let apiKeyAccounts: [String]
  let accessTokenAccounts: [String]

  func authentication(
    firstSecret: ([String]) throws -> String?
  ) throws -> VolcengineSpeechAuthentication {
    // 新版 API Key 优先。旧条目仍按 App ID + Access Token 读取。
    if let apiKey = try firstSecret(apiKeyAccounts),
      !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return .apiKey(apiKey)
    }
    guard !appID.isEmpty else {
      throw ProviderRuntimeConfigurationError.missingSecret(
        .batchASR, .apiKey, key: apiKeyAccounts.joined(separator: " 或 "))
    }
    guard let accessToken = try firstSecret(accessTokenAccounts), !accessToken.isEmpty else {
      throw ProviderRuntimeConfigurationError.missingSecret(
        .batchASR, .accessToken, key: accessTokenAccounts.joined(separator: " 或 "))
    }
    return .legacy(appID: appID, accessToken: accessToken)
  }
}

/// 从所选存储提取必备的非密字段。迁移只走 init；运行时和就绪使用同一凭证解析。
struct CloudStorageRequirements {
  private enum Location {
    case tos(bucket: String, region: String)
    case r2(accountID: String, bucket: String)
    case azure(URL)
  }

  private let storage: StorageConfiguration
  private let location: Location

  init(_ storage: StorageConfiguration) throws {
    func required(_ value: String?, field: String) throws -> String {
      let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !trimmed.isEmpty else { throw ProviderRuntimeConfigurationError.missingField(field) }
      return trimmed
    }

    self.storage = storage
    switch storage.selectedKind {
    case .volcengineTOS:
      location = try .tos(
        bucket: required(storage.tosBucket, field: "TOS 桶"),
        region: required(storage.tosRegion, field: "TOS 区域"))
    case .cloudflareR2:
      location = try .r2(
        accountID: required(storage.r2AccountID, field: "R2 Account ID"),
        bucket: required(storage.r2Bucket, field: "R2 Bucket"))
    case .azureBlob:
      let containerURLText = try required(storage.azureContainerURL, field: "Azure 容器 URL")
      guard
        let components = URLComponents(string: containerURLText),
        components.query == nil,
        components.fragment == nil,
        components.user == nil,
        components.password == nil,
        let containerURL = components.url,
        containerURL.scheme?.lowercased() == "https",
        containerURL.host != nil
      else {
        throw ProviderRuntimeConfigurationError.invalidField("Azure 容器 URL")
      }
      location = .azure(containerURL)
    }
  }

  enum ResolvedConfiguration {
    case tos(VolcengineTOSConfiguration)
    case r2(CloudflareR2Configuration)
    case azure(AzureBlobStorageConfiguration)

    func makeProvider(transport: any HTTPTransport) -> any StorageProvider {
      switch self {
      case .tos(let configuration):
        VolcengineTOSStorageProvider(configuration: configuration, transport: transport)
      case .r2(let configuration):
        CloudflareR2StorageProvider(configuration: configuration, transport: transport)
      case .azure(let configuration):
        AzureBlobStorageProvider(configuration: configuration, transport: transport)
      }
    }
  }

  func resolve(load: (String) throws -> String?) throws -> ResolvedConfiguration {
    func storageAccount(_ slot: ProviderSecretSlot) -> String {
      ProviderSettingsStore.secretAccount(slot: slot, forStorage: storage)
    }
    func required(_ slot: ProviderSecretSlot) throws -> String {
      let account = storageAccount(slot)
      guard let secret = try load(account), !secret.isEmpty else {
        throw ProviderRuntimeConfigurationError.missingSecret(.batchASR, slot, key: account)
      }
      return secret
    }

    switch location {
    case .tos(let bucket, let region):
      return try .tos(VolcengineTOSConfiguration(
        region: region, bucket: bucket,
        accessKey: required(.tosAccessKey), secretKey: required(.tosSecretKey)))
    case .r2(let accountID, let bucket):
      return try .r2(CloudflareR2Configuration(
        accountID: accountID, bucket: bucket,
        accessKey: required(.r2AccessKey), secretKey: required(.r2SecretKey)))
    case .azure(let containerURL):
      let managementSAS = try load(storageAccount(.azureManagementSAS)) ?? ""
      let accountKey = try load(storageAccount(.azureAccountKey)) ?? ""
      if !accountKey.isEmpty {
        if managementSAS.isEmpty {
          return .azure(AzureBlobStorageConfiguration(
            containerURL: containerURL, accountSharedKey: accountKey))
        }
        return .azure(AzureBlobStorageConfiguration(
          containerURL: containerURL, managementSASToken: managementSAS,
          readSASAccountKey: accountKey))
      }
      if !managementSAS.isEmpty,
        let readOnlySAS = try load(storageAccount(.azureReadOnlySAS)), !readOnlySAS.isEmpty
      {
        return .azure(AzureBlobStorageConfiguration(
          containerURL: containerURL, managementSASToken: managementSAS,
          readOnlySASToken: readOnlySAS))
      }
      throw ProviderRuntimeConfigurationError.missingSecret(
        .batchASR, .azureAccountKey, key: storageAccount(.azureAccountKey))
    }
  }
}

extension CloudTranscriptionReadiness {
  /// The 〈缺项〉 of S6 and M8, in the words of the settings page: 对象存储, 会后精转密钥, 会后精转渠道.
  /// nil when nothing is missing.
  public var missingItemsText: String? {
    guard case .missing(let issues) = self else { return nil }
    var names: [String] = []
    for issue in issues {
      let name: String
      switch issue {
      case .missingField, .invalidField:
        name = "对象存储"
      case .missingSecret(_, let slot, _):
        name = slot == .apiKey || slot == .accessToken ? "会后精转密钥" : "对象存储"
      default:
        name = "会后精转渠道"
      }
      if !names.contains(name) { names.append(name) }
    }
    return names.isEmpty ? nil : names.joined(separator: "、")
  }
}
