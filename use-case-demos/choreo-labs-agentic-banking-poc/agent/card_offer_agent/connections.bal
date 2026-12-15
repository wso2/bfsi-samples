import ballerinax/ai.anthropic;

final anthropic:ModelProvider anthropicModelprovider = check new (demoClaudeAgentManagerKey, "claude-haiku-5-5", demoClaudeAgentManagerUrl + "/v1", maxTokens = 12000, timeout = 300);
final ContextEngineMcpMcpToolkit contextEngine = check new (contextEngineMcpMcpUrl,
    httpConfig = contextEngineMcpToken == "" ? {} : {auth: {token: contextEngineMcpToken}});
final CardsDeptMcpMcpToolkit cards = check new (cardsDeptMcpMcpUrl);
final MarketingDeptMcpMcpToolkit marketing = check new (marketingDeptMcpMcpUrl);
final CoreBankingDeptMcpMcpToolkit coreBanking = check new (coreBankingDeptMcpMcpUrl);
final LendingDeptMcpMcpToolkit lending = check new (lendingDeptMcpMcpUrl);
