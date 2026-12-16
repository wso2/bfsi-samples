import ballerina/os;

configurable string demoClaudeAgentManagerUrl = os:getEnv("DEMO_CLAUDE_URL");
configurable string demoClaudeAgentManagerKey = os:getEnv("DEMO_CLAUDE_API_KEY");
configurable string contextEngineMcpMcpUrl = os:getEnv("CONTEXT_ENGINE_MCP_MCP_URL");
// The Context Engine checks the agent's token. Empty when the agent reaches the engine through an MCP proxy that adds it.
configurable string contextEngineMcpToken = os:getEnv("CONTEXT_ENGINE_MCP_TOKEN");
configurable string cardsDeptMcpMcpUrl = os:getEnv("CARDS_DEPT_MCP_MCP_URL");
configurable string marketingDeptMcpMcpUrl = os:getEnv("MARKETING_DEPT_MCP_MCP_URL");
configurable string coreBankingDeptMcpMcpUrl = os:getEnv("CORE_BANKING_DEPT_MCP_MCP_URL");
configurable string lendingDeptMcpMcpUrl = os:getEnv("LENDING_DEPT_MCP_MCP_URL");
