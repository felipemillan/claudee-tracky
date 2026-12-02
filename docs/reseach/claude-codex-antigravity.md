# **Telemetry, Observability, and Session Tracking in Modern AI Coding Agents**

The deployment of autonomous AI coding assistants, specifically Anthropic's Claude Code and Google's Antigravity Command Line Interface (CLI), has precipitated a paradigm shift in software development workflows. Unlike traditional, stateless large language model (LLM) wrappers, these tools operate as stateful, multi-turn agents capable of modifying file systems, executing shell commands, spawning subagents, and integrating deeply with enterprise infrastructure. Consequently, comprehensive tracking and observability are no longer optional features; they are critical requirements for financial management, context window optimization, security auditing, and system performance diagnostics.  
Analyzing the telemetry architectures of Claude Code and Antigravity reveals highly sophisticated mechanisms designed to capture real-time session data, persist historical artifacts, and export enterprise-grade OpenTelemetry (OTEL) signals. This report provides an exhaustive architectural analysis of how these platforms track and expose agent behavior, ranging from active in-terminal monitors to centralized security information and event management (SIEM) integrations.

## **Active Session Tracking: Built-In Commands and Real-Time Dashboards**

For engineers operating directly within the terminal, real-time visibility into token expenditure, memory saturation, and background task execution is essential. Both Claude Code and the Antigravity CLI provide a suite of built-in slash commands and customizable terminal status lines designed to expose immediate operational metrics without breaking the developer's workflow.

### **Command-Line Interface (CLI) Telemetry Integration**

The terminal interfaces of both agents offer dedicated commands for visualizing their active state. These tools serve as the primary mechanisms for users to manage their API costs, understand when a session's semantic memory requires compaction, and oversee asynchronous operations. The following table details the primary tracking and monitoring commands available across both platforms, directly addressing the core comparative requirements of agent observability.

| Command | Info | Claude Code or Antigravity |
| :---- | :---- | :---- |
| /usage (or /cost) | Tracks exact token spend (input, output, cache read/write) and estimated USD cost. For Pro/Max plans, it tracks progress within 5-hour and 1-week quota limits, breaking down costs by specific skills, subagents, and Model Context Protocol (MCP) servers. | Claude Code |
| /context | Visualizes current context window saturation as a colored grid. It tracks the exact token volume consumed by conversation history, file contents, command outputs, system prompts, and MCP context to guide memory compaction decisions. | Both (Claude Code / Antigravity) |
| /stats | Opens a dashboard UI tracking historical usage heatmaps, total session counts, token totals segmented by model, and daily activity streaks. | Claude Code |
| /statusline | Opens a customization overlay or generates a script to parse live JSON data into a persistent terminal footer showing context usage, git status, and cumulative cost. | Both (Claude Code / Antigravity) |
| /usage (or /quota) | Refreshes model configuration and opens an interactive Text User Interface (TUI) panel displaying quota limits, remaining requests, and remaining tokens per model (e.g., Gemini 3.5 Flash, Gemini 3.1 Pro). | Antigravity |
| /tasks | Opens a Task Manager panel to monitor background shell execution logs and asynchronous operations. | Antigravity |
| /agents | Opens an Agent Manager panel to switch between custom agents and monitor the live activity of background subagents. | Antigravity |
| /artifact (or Ctrl+R) | Opens the Artifact Review Panel to track, review, and approve generated documents or code blocks before they are committed to the file system. | Antigravity |
| /hooks | Browses active pre-flight and post-format script hooks, providing visibility into the automated interception of tool calls. | Antigravity |
| /diff | Opens the Interactive Diff Viewer to track line-by-line changes, conversation turns, and pending commits. | Antigravity |
| /fork (or /branch) | Clones the current conversation thread and its context into a new parallel session, allowing for isolated tracking of experimental implementation paths. | Antigravity |

1  
In Claude Code, typing /usage triggers a merged dialog (introduced in newer versions to consolidate the older /cost and /stats commands) that provides a comprehensive breakdown of token economics2. This goes beyond aggregate counts, explicitly segmenting consumption into base input tokens, output tokens, cache creation tokens, and cache read tokens2. Because cache read tokens are billed at a significantly lower rate than standard input tokens, this granularity is vital for accurate financial forecasting during extended debugging sessions.  
The Antigravity CLI mirrors this functionality through its /usage (or /quota) command. Upon execution, Antigravity initiates an active refresh, synchronizing the local disk quota status with the backend service4. This ensures that the interactive TUI panel displays the absolute latest breakdown of remaining requests and tokens across all supported reasoning models4.

### **Continuous Status Line Telemetry**

Beyond manual slash commands, continuous tracking is achieved through customizable status lines. The status line provides a persistent, at-a-glance view of the agent's load, rendering in its own row above the built-in footer badges5.  
In Claude Code, this feature operates by streaming structured JSON session data directly to a user-defined shell script via standard input (stdin)5. The script parses this JSON and outputs a string that Claude Code displays in real-time. This data stream exposes a highly granular, continuously updating set of operational metrics.

| Status Line JSON Field | Telemetry Description |
| :---- | :---- |
| model.id, model.display\_name | The exact identifier and display name of the currently active reasoning model. |
| cwd, workspace.current\_dir | The active working directory, crucial for tracking environment context shifts. |
| workspace.git\_worktree | The Git worktree name, if the directory operates inside a linked worktree. |
| workspace.repo.name, workspace.repo.owner | Repository identity parsed from the origin remote (e.g., "claude-code", "anthropics"). |
| cost.total\_cost\_usd | The estimated cumulative session cost in USD, computed client-side. |
| cost.total\_api\_duration\_ms | The total time the session has spent waiting for API responses, serving as a latency metric. |
| cost.total\_lines\_added / removed | Precise tracking of code modification volume. |
| context\_window.used\_percentage | Pre-calculated percentage of the maximum context window currently consumed. |
| context\_window.total\_input\_tokens | The absolute token count currently in the context window, inclusive of cache reads and writes. |
| context\_window.current\_usage | A nested object tracking exact input, output, cache creation, and cache read tokens from the *last* API call. |
| exceeds\_200k\_tokens | A boolean flag indicating if the total token count exceeds the standard 200K threshold, warning users of potential extended-context billing rates. |
| effort.level | Tracks the live session reasoning effort parameter (e.g., low, medium, high, xhigh). |
| rate\_limits.five\_hour.used\_percentage | The percentage of the 5-hour rolling rate limit currently consumed. |

5  
This JSON payload allows developers to construct visually dense, color-coded terminal footers. For instance, a script can read context\_window.used\_percentage and output a green progress bar that transitions to red as saturation approaches 90%, or read context\_window.current\_usage.cache\_read\_input\_tokens to continuously display the financial efficiency of prompt caching6.  
The Antigravity CLI offers similar capabilities, managed directly through its settings.json file or the /statusline overlay3. Antigravity's status bar natively integrates alert mechanisms, allowing users to press Ctrl+K (prompt.fast\_approve) to instantly approve pending subagent actions surfaced directly in the status feed3. Furthermore, visual tracking animations can be customized via the runningLightSpeed parameter in the configuration file, dictating how aggressively the CLI signals background execution states3.

## **Local Artifact Architecture and Historical Traceability**

The ability to audit past agent actions is crucial for enterprise security, compliance, and developer productivity. However, Claude Code and Antigravity take fundamentally divergent approaches to structuring and storing this historical data on the local file system.

### **Claude Code: The JSONL Directed Acyclic Graph (DAG)**

Claude Code stores complete, machine-readable transcripts of every session on the local disk. These are not mere summaries; they are exact, unredacted logs encompassing tool calls, extended thinking blocks, subagent spawns, and git state snapshots8. These artifacts are stored at \~/.claude/projects/\<URL-encoded-path\>/sessions/ (macOS/Linux) or %USERPROFILE%\\.claude\\projects\\ (Windows) as plain-text JSONL (JSON Lines) files8.  
A critical architectural insight regarding these files is that they do not represent a simple linear history. Instead, the JSONL format functions as a Directed Acyclic Graph (DAG)8. Every JSON record shares a common envelope containing a uuid and a parentUuid8. This parentUuid points directly to the preceding interaction8. Consequently, when a conversation branches—whether a user rewinds a session using /rewind or a parallel subagent explores an alternative implementation—the system creates a new chain of messages linked by parent identifiers8. This DAG structure allows precise, deterministic reconstruction of any execution path, regardless of how many parallel tasks the agent orchestrated.  
The JSONL files track seven distinct message topologies:

> 1. **User Records:** These capture the verbatim prompt text submitted by the operator, as well as the output of pre-flight hooks or context injected from CLAUDE.md files8.  
> 2. **Assistant Records:** These contain the model's generated responses. Crucially, they include distinct blocks for the model's "thinking" or extended reasoning layer, allowing auditors to read the internal monologue of the agent before it executed a tool8.  
> 3. **Tool Result Records:** These archive the precise output returned by the execution environment. This includes the exact arguments passed to bash commands, standard output (stdout), and any permissions granted or denied by the user8.  
> 4. **System Records:** These store the initial systemic context and constraints placed upon the agent.  
> 5. **File-History-Snapshot Records:** A vital safety feature, these records capture the exact state of the Git tree and the contents of a file *before* Claude Code applies an edit8. The pre-edit content is backed up by a content hash under \~/.claude/file-history/, ensuring non-destructive traceability12.  
> 6. **Summary Records:** When the context window reaches saturation, Claude Code performs a compaction routine. This creates a summary checkpoint record in the JSONL file, allowing the agent to truncate older messages from the active prompt while preserving the narrative8.  
> 7. **Result Records:** These serve as session completion markers8.

While the JSONL architecture provides unparalleled transparency, it introduces distinct tracking risks related to context truncation. If an agent executes a Read tool on a file exceeding approximately 60KB (or 28KB for specific skill definitions), the system truncates the response to prevent context overflow14. The agent may silently treat this truncated preview as the complete file, potentially dropping critical security guardrails from its memory15. Consequently, parsing the local .jsonl files is the only reliable method for an auditor to verify whether the agent actually ingested the entirety of a required compliance document.

### **Antigravity CLI: SQLite Write-Ahead Logging and Protobuf Serialization**

In stark contrast, Google's Antigravity CLI optimizes for high-throughput, multi-agent state persistence by abandoning plain text in favor of SQLite databases populated with Protocol Buffer (Protobuf) payloads16. Stored within the \~/.gemini/antigravity-cli/conversations/ directory, each session is managed as an individual .db file utilizing a Write-Ahead Logging (WAL) configuration16.  
The database schema distributes session data across specific tables, including trajectory\_meta, steps, gen\_metadata, executor\_metadata, and parent\_references18. While this design allows for efficient state recovery and rapid querying by the core Antigravity 2.0 agent engine, it heavily obfuscates the data for local users and independent auditing tools.  
Because the payloads within these tables are compressed binary blobs encoded via Protobuf, extracting token consumption, working directories, or conversation flow requires a bespoke decoder17. Protobuf serialization relies on numerical field identifiers rather than semantic string names17. Consequently, local tracking initiatives often struggle to parse these files; extracting an input\_tokens count or a cwd (current working directory) variable requires correlating raw binary arrays against undocumented, evolving field numbers17.  
Despite this opacity, specialized community bridges—such as pi-antigravity-bridge—have successfully reverse-engineered parts of this schema. By polling the SQLite database and decoding the Protobuf step payloads, these tools can stream the agent's text and token accounting back into alternative user interfaces, proving that comprehensive historical tracking is possible, albeit computationally complex, under the Antigravity architecture20.

## **Deep Observability: Enterprise OpenTelemetry (OTEL) Integration**

Local files and slash commands are sufficient for individual developers, but organizational deployments require centralized, tamper-evident tracking. To address this, both Claude Code and Antigravity implement the OpenTelemetry (OTEL) standard, enabling the export of enterprise-grade metrics, structured logs, and distributed traces to observability backends such as Prometheus, Grafana, Datadog, or Dash014.

### **Claude Code's Telemetry Pipeline**

Claude Code's OTEL implementation is activated via environment variables (e.g., CLAUDE\_CODE\_ENABLE\_TELEMETRY=1) or through a persistent \~/.config/claude-code/.env.telemetry settings file14. The architecture independently supports three distinct signal exporters, allowing platform engineers to enable only the data streams required for their specific monitoring posture.

#### **Time-Series Metrics**

Metrics are controlled via the OTEL\_METRICS\_EXPORTER variable and track the volumetric and financial impact of the agent14. High-value telemetry points include:

* claude\_code.session.count: Incremented at the start of every session, this tracks overall deployment frequency and adoption14.  
* claude\_code.cost.usage: Measures precise USD expenditure. This metric is enriched with high-cardinality attributes such as the specific model, the effort level applied, and the exact agent.name or skill.name responsible for the spend14.  
* claude\_code.lines\_of\_code.count: Tracks code modification throughput, categorized by added or removed attributes14.  
* claude\_code.code\_edit\_tool.decision: A vital security metric that audits the volume of permission approvals versus rejections, highlighting how frequently developers override sandbox constraints14.  
* claude\_code.pull\_request.count and claude\_code.commit.count: Measure the agent's downstream impact on version control systems14.

#### **Structured Log Events**

Log exports are managed via the OTEL\_LOGS\_EXPORTER variable and provide a chronological, structured record of system events14. To construct an end-to-end view of the system, Claude Code relies on powerful correlation identifiers. Every event generated during the processing of a single user command is tagged with a prompt.id (a UUID v4)14. Furthermore, message.uuid ties events back to the local transcript, and client\_request\_id links the local action to the remote Anthropic API payload14.  
The primary event is claude\_code.user\_prompt, which records the exact timestamp, prompt length, and sequence order of the user's interaction14. Other critical security events include API errors, tool execution decisions, changes to permission modes (e.g., switching from ask to allow), and MCP server connections14. By routing these events to a SIEM, security teams can detect if an agent continuously fails API authentication or if a developer bypasses an organizational permission policy.

#### **Distributed Traces (Beta)**

For profound systemic visibility, Claude Code supports distributed tracing via the OTEL\_TRACES\_EXPORTER and CLAUDE\_CODE\_ENHANCED\_TELEMETRY\_BETA=1 variables14. Tracing constructs a hierarchical span tree illustrating exactly how an interaction flows through the system.  
The root span is claude\_code.interaction, which encapsulates the entire prompt lifecycle. Beneath this, child spans such as claude\_code.llm\_request (tracking network latency to the API) and claude\_code.tool (tracking local execution) are nested14. Crucially, the tool spans further bifurcate into claude\_code.tool.blocked\_on\_user (measuring the time the agent sat idle waiting for human permission) and claude\_code.tool.execution (measuring actual runtime)14.  
Context propagation is maintained throughout this tree. When Claude Code executes a Bash or PowerShell command, it automatically injects a TRACEPARENT environment variable into the subprocess14. This allows custom scripts, hooks, or testing frameworks invoked by the agent to parent their own internal telemetry back to the agent's trace, providing an unbroken observability chain from the initial prompt down to the deepest compiler error14.

#### **OTEL Configuration, Security, and Privacy Controls**

Deploying telemetry for an autonomous agent requires stringent privacy controls to prevent the exfiltration of proprietary source code or Personally Identifiable Information (PII) to a centralized logging server. Claude Code enforces metadata-first logging by default; prompt content, tool arguments, and raw API bodies are aggressively redacted14.  
Security engineers must explicitly opt-in to content logging using specific environment variables:

| Environment Variable | Impact on Observability and Privacy |
| :---- | :---- |
| OTEL\_EXPORTER\_OTLP\_PROTOCOL | Dictates the transmission format. Must explicitly be set to http/json or grpc, as default protobuf formats may fail depending on the collector configuration. |
| OTEL\_LOG\_USER\_PROMPTS | If set to 1, exports the unredacted, verbatim text of the user's prompt to the telemetry backend. |
| OTEL\_LOG\_TOOL\_DETAILS | If set to 1, exposes the exact parameters passed to tools. This unmasks Bash commands, file paths, MCP server names, and user-authored workflows. Essential for SIEM auditing, but carries a high risk of leaking secrets passed as command-line arguments. |
| OTEL\_LOG\_TOOL\_CONTENT | If set to 1 (and tracing is active), includes the raw standard output (stdout) of tools, including file contents read by the agent. |
| OTEL\_LOG\_RAW\_API\_BODIES | If enabled, emits the entire JSON-serialized payload of the Anthropic Messages API request and response. Because this includes the full conversation history and system prompt, enabling it implies consent to expose all context. It can be written to local files using file: to avoid network transmission. |
| CLAUDE\_CODE\_OTEL\_CONTENT\_MAX\_LENGTH | Defines the maximum truncation threshold for content-bearing attributes, defaulting to 61,440 code units (60 KB) to prevent overwhelming the telemetry backend. |

14  
To prevent developers from overriding these settings or redirecting telemetry to unauthorized endpoints, organizations can deploy a managed-settings.json file14. When variables like OTEL\_EXPORTER\_OTLP\_ENDPOINT or OTEL\_EXPORTER\_OTLP\_HEADERS are defined at the managed level, Claude Code automatically strips any conflicting developer-set environment variables at startup14. This guarantees that all audit evidence reliably reaches the enterprise SIEM.

### **Antigravity CLI and Generative AI Semantic Conventions**

The Antigravity CLI mirrors this enterprise posture by integrating directly with OpenTelemetry and Google Cloud Monitoring17. Configuration is handled within the .gemini/settings.json file, allowing organizations to set "telemetry": { "enabled": true, "target": "gcp" } for direct ingestion into Cloud Logging and Cloud Trace25.  
A significant architectural advantage of Antigravity is its early adoption of the OpenTelemetry Generative AI Semantic Conventions26. Rather than relying on proprietary metric naming, Antigravity emits standardized attributes such as gen\_ai.client.token.usage, gen\_ai.usage.input\_tokens, gen\_ai.agent.name, and gen\_ai.conversation.id17. This standardization allows organizations to monitor Antigravity consumption using the exact same Grafana dashboards or Prometheus queries they use for other enterprise LLM deployments, without requiring custom data transformation layers17.  
Furthermore, the Google Antigravity SDK extends this observability down to the programmatic level. Developers building custom applications on the Antigravity engine can access token usage metadata per-turn and directly observe the model's live reasoning traces, allowing for real-time optimization of agent behavior27.

## **Third-Party Analytics: Visual Tracking and Predictive Modeling**

Because both Claude Code and Antigravity store highly detailed, granular data on the local disk, a robust ecosystem of third-party monitoring utilities has emerged. These tools parse local JSONL and SQLite files to provide actionable visual dashboards, circumventing the need for complex, centralized OTEL infrastructure for individual developers or small teams.

### **Unified Cross-CLI Reporting: ccusage**

For developers operating in heterogenous environments, ccusage serves as a unified command-line analytics engine28. Rather than binding to a single platform, ccusage automatically discovers and reads local usage logs from over a dozen coding agents, including Claude Code, Antigravity, Codex, Gemini CLI, and GitHub Copilot CLI28.  
By parsing these logs, ccusage generates tabular reports of daily, weekly, and monthly API costs28. It is highly optimized for complex billing mechanics, tracking cache creation and cache read tokens separately, which is critical for understanding actual expenditure28. Furthermore, ccusage includes an offline mode (--offline) that relies on a pre-cached LiteLLM pricing snapshot, allowing developers to generate precise cost estimates even when operating in air-gapped or restricted network environments28.

### **Native Visual Dashboards: Claude Usage Tracker**

For macOS environments, the Claude Usage Tracker provides a native Swift/SwiftUI menu bar application30. Rather than requiring developers to open a terminal, this tool parses local Claude settings and keychain credentials to provide continuous, ambient monitoring30.  
The application tracks the 5-hour rolling session window, weekly usage limits, and specific consumption metrics for premium models like Opus30. It supports multi-profile management, allowing freelancers or agency developers to isolate API costs and usage statistics across different client accounts30. Advanced features include a "Dynamic Island" HUD that displays current tool execution and session status, as well as a deeply customizable terminal status line integration that injects color-coded usage bars and pace markers directly into the developer's active shell30.

### **Machine Learning and Predictive Analytics: claude-monitor**

The most advanced local tracking implementations leverage statistical modeling to forecast future consumption. claude-monitor (or Claude-Code-Usage-Monitor) is a Python-based utility that operates as a split-terminal dashboard32.  
Rather than merely reporting past usage, claude-monitor analyzes a developer's historical session data—typically analyzing all sessions across the preceding 192 hours (8 days)—to calculate 90th percentile (P90) burn rates32. By running these localized machine learning overlays against active token consumption, the software intelligently forecasts exactly when an active session will hit organizational or plan-based rate limits32. This predictive capability is invaluable for engineers engaged in complex, multi-file refactoring tasks, ensuring they are not abruptly locked out of their coding assistant mid-execution.

## **Conclusion**

The tracking and observability frameworks embedded within Claude Code and the Antigravity CLI represent a fundamental maturation in AI-assisted software engineering. The telemetry data generated by these agents moves beyond simple metrics of developer productivity—such as lines of code generated—and instead measures holistic, systemic orchestration, including subagent efficiency, granular token caching economics, and autonomous permission decisions.  
The architectural choices made by each platform dictate their respective strengths. Claude Code's DAG-oriented JSONL format provides unparalleled transparency for post-incident forensics, while Antigravity's compressed SQLite and Protobuf implementation sacrifices local readability for high-speed, multi-agent state recovery. However, both platforms converge on the absolute necessity of OpenTelemetry. By emitting standardized metrics, structured events, and distributed traces—backed by rigorous privacy controls and enterprise policy enforcement—these telemetry systems transform autonomous coding models from experimental, opaque utilities into governable, observable, and enterprise-ready infrastructure.

#### **Works cited**

> 1. Claude Code Commands: The Ultimate Reference \- Gradually AI, [https://www.gradually.ai/en/claude-code-commands/](https://www.gradually.ai/en/claude-code-commands/)  
> 2. Claude Code Cheat Sheet 2026: Shortcuts, Commands & Flags \- Blake Crosley, [https://blakecrosley.com/guides/claude-code-cheatsheet](https://blakecrosley.com/guides/claude-code-cheatsheet)  
> 3. CLI Reference | Google Antigravity Docs, [https://antigravity.google/docs/cli/reference/](https://antigravity.google/docs/cli/reference/)  
> 4. Model Quotas (/usage) | Google Antigravity Docs, [https://antigravity.google/docs/cli/commands/usage/](https://antigravity.google/docs/cli/commands/usage/)  
> 5. Customize your status line \- Claude Code Docs, [https://code.claude.com/docs/en/statusline](https://code.claude.com/docs/en/statusline)  
> 6. Claude Code Status Line \- Complete Guide: all fields, config, ready-to-use scripts · GitHub, [https://gist.github.com/AKCodez/ffb420ba6a7662b5c3dda2edce7783de](https://gist.github.com/AKCodez/ffb420ba6a7662b5c3dda2edce7783de)  
> 7. Trying Out Google's New TUI Antigravity CLI \- Zenn, [https://zenn.dev/hoki621/articles/how-to-agy-cli?locale=en](https://zenn.dev/hoki621/articles/how-to-agy-cli?locale=en)  
> 8. Inside Claude Code: The Session File Format and How to Inspect It \- Medium, [https://databunny.medium.com/inside-claude-code-the-session-file-format-and-how-to-inspect-it-b9998e66d56b](https://databunny.medium.com/inside-claude-code-the-session-file-format-and-how-to-inspect-it-b9998e66d56b)  
> 9. Unlocking Your Claude History, Part 1 | by Raymond E Peck III | Medium, [https://medium.com/@raymondpeck/unlocking-your-claude-history-part-1-f19000c05655](https://medium.com/@raymondpeck/unlocking-your-claude-history-part-1-f19000c05655)  
> 10. coding-agent-visualizer \- npm Package Security Analysis \- So, [https://socket.dev/npm/package/coding-agent-visualizer](https://socket.dev/npm/package/coding-agent-visualizer)  
> 11. Time-Travel Chat: Forking Conversation Trees from a Checkpoint, [https://wal.sh/research/2026-repl-driven-chat-mutation/](https://wal.sh/research/2026-repl-driven-chat-mutation/)  
> 12. How Claude Code Manages Local Storage for AI Agents \- Milvus Blog, [https://milvus.io/blog/why-claude-code-feels-so-stable-a-developers-deep-dive-into-its-local-storage-design.md](https://milvus.io/blog/why-claude-code-feels-so-stable-a-developers-deep-dive-into-its-local-storage-design.md)  
> 13. Cowork: Context compaction permanently removes scrollable conversation history from UI · Issue \#37273 · anthropics/claude-code \- GitHub, [https://github.com/anthropics/claude-code/issues/37273](https://github.com/anthropics/claude-code/issues/37273)  
> 14. Monitoring \- Claude Code Docs, [https://code.claude.com/docs/en/monitoring-usage](https://code.claude.com/docs/en/monitoring-usage)  
> 15. \[BUG\] Read tool truncation causes agents to silently lose guardrails from instruction files · Issue \#28783 · anthropics/claude-code \- GitHub, [https://github.com/anthropics/claude-code/issues/28783](https://github.com/anthropics/claude-code/issues/28783)  
> 16. Antigravity / Gemini \- Continuum, [https://continuum-b32033f2.mintlify.app/providers/antigravity](https://continuum-b32033f2.mintlify.app/providers/antigravity)  
> 17. Feature request: Support Gemini CLI-compatible OTLP/OpenTelemetry token usage export · Issue \#366 · google-antigravity/antigravity-cli \- GitHub, [https://github.com/google-antigravity/antigravity-cli/issues/366](https://github.com/google-antigravity/antigravity-cli/issues/366)  
> 18. global-discover misses Antigravity CLI (agy) sessions — scans legacy \~/.gemini/tmp JSON, not \~/.gemini/antigravity-cli/conversations/\*.db · Issue \#1977 · garrytan/gstack \- GitHub, [https://github.com/garrytan/gstack/issues/1977](https://github.com/garrytan/gstack/issues/1977)  
> 19. Changelog \- Google Antigravity, [https://antigravity.google/changelog](https://antigravity.google/changelog)  
> 20. estebanforge/pi-antigravity-bridge · Packages \- Pi Coding Agent, [https://pi.dev/packages/@estebanforge/pi-antigravity-bridge](https://pi.dev/packages/@estebanforge/pi-antigravity-bridge)  
> 21. Monitoring Claude Code Usage and Costs with OpenTelemetry \- Dash0, [https://www.dash0.com/guides/monitoring-claude-code-opentelemetry](https://www.dash0.com/guides/monitoring-claude-code-opentelemetry)  
> 22. claude-code-telemetry/docs/ENVIRONMENT\_VARIABLES.md at main \- GitHub, [https://github.com/lainra/claude-code-telemetry/blob/main/docs/ENVIRONMENT\_VARIABLES.md](https://github.com/lainra/claude-code-telemetry/blob/main/docs/ENVIRONMENT_VARIABLES.md)  
> 23. Observability with OpenTelemetry \- Claude Code Docs, [https://code.claude.com/docs/en/agent-sdk/observability](https://code.claude.com/docs/en/agent-sdk/observability)  
> 24. Claude Code Control and Observability with OpenTelemetry: Metrics, Events, Traces, Hooks, MCP, and SIEM | General Analysis, [https://generalanalysis.com/guides/claude-code-control-observability-opentelemetry](https://generalanalysis.com/guides/claude-code-control-observability-opentelemetry)  
> 25. Observability with OpenTelemetry \- Gemini CLI, [https://geminicli.com/docs/cli/telemetry/](https://geminicli.com/docs/cli/telemetry/)  
> 26. Gemini Enterprise release notes | Google Cloud Documentation, [https://docs.cloud.google.com/gemini/enterprise/docs/release-notes](https://docs.cloud.google.com/gemini/enterprise/docs/release-notes)  
> 27. Google Antigravity SDK, [https://antigravity.google/blog/introducing-google-antigravity-sdk](https://antigravity.google/blog/introducing-google-antigravity-sdk)  
> 28. npx ccusage \- GitHub, [https://github.com/ccusage/ccusage](https://github.com/ccusage/ccusage)  
> 29. ccusage, [https://ccusage.com/](https://ccusage.com/)  
> 30. GitHub \- hamed-elfayome/Claude-Usage-Tracker: Native macOS menu bar app for tracking Claude AI usage limits in real-time. Built with Swift/SwiftUI., [https://github.com/hamed-elfayome/Claude-Usage-Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker)  
> 31. Claude-Usage-Tracker \- AI Agents on GitHub (3.3k ) | SkillsLLM, [https://skillsllm.com/skill/claude-usage-tracker](https://skillsllm.com/skill/claude-usage-tracker)  
> 32. Maciek-roboblog/Claude-Code-Usage-Monitor \- GitHub, [https://github.com/Maciek-roboblog/Claude-Code-Usage-Monitor](https://github.com/Maciek-roboblog/Claude-Code-Usage-Monitor)

# **Observability and Telemetry in OpenAI Codex: A Comprehensive Analysis of Session Tracking, File Parsing, and Cost Mechanics**

The deployment of autonomous coding agents within enterprise development environments introduces unprecedented challenges in observability, cost management, and security governance. As artificial intelligence models transition from stateless conversational interfaces to stateful, terminal-integrated agents, the necessity for rigorous telemetry becomes paramount. OpenAI Codex CLI represents a sophisticated agentic execution environment that requires a layered approach to monitoring. Unlike traditional software applications that emit standardized metrics by default, tracking the behavior, context pressure, and financial footprint of a Codex session demands a synthesis of interactive command utilities, local file parsing, third-party analytics, and external proxy architectures.  
This report provides an exhaustive, actionable breakdown of tracking and telemetry mechanisms for OpenAI Codex sessions. The analysis deconstructs built-in diagnostic slash commands, the structural anatomy of local session files, the implementation of external metering proxies to compensate for the absence of native OpenTelemetry, and the utilization of third-party command-line analytics tools. By examining the interplay between context window management, caching economics, and usage quota surfaces, this document establishes a comprehensive framework for systems architects to govern autonomous coding sessions effectively.

## **1\. Tactical Session Governance: Built-in Slash Commands**

The primary layer of observability in the Codex CLI occurs directly at the interactive prompt. The terminal user interface (TUI) provides a suite of slash commands designed to offer real-time visibility into session state, model configuration, and context accumulation. These commands function as tactical instruments, allowing the operator to steer the agent, preempt context exhaustion, and mitigate runaway token consumption without leaving the development environment.

### **1.1 Context and State Diagnostics**

Maintaining awareness of context window utilization is critical for both performance degradation prevention and cost control. As an agent iteratively reads files, executes shell commands, and receives error traces, the context window fills rapidly. The built-in commands provide immediate, ephemeral snapshots of this pressure.  
The primary diagnostic command is /status, which outputs the current session configuration and token usage state. When executed within an active Codex CLI session, /status reveals the active model (e.g., gpt-4o-codex), the current approval mode, and the provider-reported percentage of the rate limit utilized, alongside reset timers. However, it is imperative to understand the epistemological boundaries of this command. The /status output represents the session-level working state; it is an active surface signal rather than a permanent historical ledger. It does not provide cross-product quota proof or historical API billing data, meaning it is insufficient for end-of-month accounting.  
For continuous visibility, operators utilize the /statusline command. This utility configures a persistent footer at the base of the terminal interface, projecting critical metrics directly into the operator's peripheral vision. By embedding token counters, context utilization percentages, the current working directory, and the active git branch into the status line, the operator is absolved of the need to repeatedly invoke /status manually. The strategic deployment of /statusline is particularly crucial during extended refactoring sessions, as it provides an early warning system for context saturation and escalating costs.

### **1.2 Operational Control and Context Manipulation**

Beyond passive observation, the CLI offers commands to actively manipulate the session's memory and execution parameters. The /compact command is a vital mechanism for context optimization. When invoked, Codex processes the existing conversation history, distilling key decisions, code modifications, and environmental context into a condensed summary. This intentional truncation reduces the token footprint, lowering the financial cost of subsequent turns and improving response latency, while preserving the semantic trajectory of the session.  
The /history command provides a localized view of the current session's exchanges, allowing the operator to audit the sequence of prompts and tool executions that led to the current state. If a deviation from the desired architecture is observed, the /undo command reverts the most recent file modification executed by Codex, interfacing directly with the agent's internal version tracking.  
Session autonomy is governed by the /mode command, which toggles between distinct operational states: suggest (requiring manual approval for all changes), auto-edit (allowing autonomous file edits but requiring confirmation for shell commands), and full-auto (granting complete, unprompted execution authority). The selection of full-auto exponentially increases the need for robust external telemetry, as the agent can execute loops of rapid, costly API calls without human intervention. The /model command allows for mid-session model swapping (e.g., transitioning from a heavy reasoning model to a lighter variant), providing a manual lever for cost optimization.

| Command Category | Command | Primary Function | Observability / Control Impact |
| :---- | :---- | :---- | :---- |
| **Diagnostics** | /status | Displays active configuration and token usage. | Provides immediate context pressure and model state. |
| **Diagnostics** | /statusline | Configures a persistent TUI footer. | Ensures continuous visibility of context metrics during long tasks. |
| **Context Management** | /compact | Condenses conversation history. | Drastically reduces token footprint; mitigates latency. |
| **Context Management** | /history | Outputs current session exchanges. | Facilitates localized auditing of the agent's reasoning path. |
| **Execution Control** | /mode | Toggles approval autonomy. | Determines the risk profile of the session (e.g., full-auto vs. suggest). |
| **Execution Control** | /model | Switches reasoning models dynamically. | Allows tactical cost reduction without losing session state. |
| **Integration** | /mcp | Displays active Model Context Protocol tools. | Verifies connected external servers and tool availability. |
| **Lifecycle** | /clear | Resets conversation context. | Initializes a fresh context window without restarting the CLI. |
| **Lifecycle** | /resume | Continues a previous session. | Restores historical context from disk-based transcripts. |

### **1.3 The Evolution of Cost Visibility Commands**

The developer community and enterprise users have actively campaigned for deeper financial visibility directly within the CLI. Historical issue tracking reveals extensive requests (such as RFC \#117, \#213, and \#5085) to implement a native /cost command modeled on similar features found in competing agents. The proposed /cost command would output a formatted summary detailing the total session cost in USD, total API duration, wall-clock duration, and net code changes (lines added and removed).  
Despite these detailed specifications and the evident demand for in-session financial accounting, native dollar-cost tracking remains absent from the default Codex CLI. The CLI surfaces raw token counts and context gauges, but it deliberately avoids translating these metrics into fiat currency internally. This architectural decision forces organizations to look beyond the interactive terminal, relying on local file parsing, external analytics CLIs, and proxy networks to achieve true financial observability.

## **2\. The OpenTelemetry Deficit and Industry Benchmarks**

In modern cloud-native ecosystems, OpenTelemetry (OTLP) serves as the ubiquitous standard for exporting metrics, logs, and distributed traces. For an enterprise security operations center (SOC) or a platform engineering team to monitor fleet-wide agent behavior, standard OTLP emission is highly desirable. Analyzing the telemetry posture of OpenAI Codex requires benchmarking it against competing contemporary agents, specifically Anthropic's Claude Code and Google's Antigravity (Gemini CLI), to understand the extent of Codex's native telemetry limitations.

### **2.1 The Industry Standard: Native OTLP Integration**

Contemporary autonomous CLIs have integrated OpenTelemetry as a first-class feature, utilizing standardized generative AI semantic conventions. For instance, Anthropic's Claude Code allows operators to emit rich telemetry simply by configuring environment variables. By setting a master switch like CLAUDE\_CODE\_ENABLE\_TELEMETRY=1 and defining target endpoints through variables such as OTEL\_METRICS\_EXPORTER=otlp and OTEL\_EXPORTER\_OTLP\_ENDPOINT, the agent automatically routes time-series data and structured logs to a designated collector.  
These systems emit precise, highly granular metrics. Claude Code, for example, transmits standardized events such as claude\_code.session.count, claude\_code.cost.usage, and claude\_code.token.usage, alongside structured logs detailing tool decisions and file modifications. Advanced configurations even support distributed tracing via W3C trace contexts (TRACEPARENT), linking a single human prompt through the CLI to the underlying LLM API request and subsequent subprocess executions. Similarly, the Gemini CLI supports OTLP export via a .gemini/settings.json configuration block, emitting metrics such as gen\_ai.client.token.usage directly to Google Cloud Monitoring or a local Prometheus instance.

### **2.2 Codex's Telemetry Constraints**

Unlike these alternatives, OpenAI Codex currently lacks native OpenTelemetry export capabilities for its token usage, financial metrics, and operational traces. Standard OTLP environment variables (OTEL\_METRICS\_EXPORTER, etc.) do not trigger native metric emission for token accounting in Codex, and the agent does not provide a documented, machine-readable OTLP export path.

| Telemetry Feature | Industry Benchmark (e.g., Claude Code/Gemini) | OpenAI Codex CLI | Observability Impact |
| :---- | :---- | :---- | :---- |
| **Standard OTLP Export** | Native support via OTEL\_\* variables. | Unsupported natively. | Prevents direct ingestion into Datadog, Splunk, or Prometheus without a proxy. |
| **Token Usage Metric** | Emits standardized counters (e.g., gen\_ai.usage). | Surfaces only in TUI or local files. | Makes fleet-wide token tracking impossible without secondary parsing tools. |
| **Cost Tracking Metric** | Emits calculated cost vectors (e.g., cost.total\_cost\_usd). | Raw tokens only; no native price mapping. | Requires manual cross-referencing against API pricing sheets. |
| **Distributed Tracing** | Propagates W3C traceparent headers. | No native trace context propagation. | Obscures the causal link between a user prompt and internal API loops. |
| **Tool Execution Logs** | Emits tool\_result and tool\_decision events. | Recorded in local JSONL rollouts. | Requires custom file-tailing agents to feed security information events (SIEM). |

The absence of a native OTLP pipeline in Codex is not merely an inconvenience; it represents a fundamental architectural gap for enterprise deployments. Without a stream of structured events reporting what the agent is doing, security teams cannot build real-time alerts for unauthorized file access, and platform teams cannot automatically correlate spikes in API billing with specific developer sessions. Consequently, organizations utilizing Codex must synthesize their own observability pipelines using local log parsers and external network proxies.

## **3\. Local Session Architecture and Transcript Parsing**

When a Codex session concludes, is interrupted, or crashes, the terminal output and execution history are not lost. The agent maintains a rigorous, on-disk recording of every interaction, providing the foundational dataset for offline telemetry, cost estimation, and asynchronous security auditing. Understanding the directory structure, file formats, and data schemas of these local logs is essential for building custom observability pipelines that compensate for the lack of native OTLP.

### **3.1 The Rollout File Structure and JSONL Advantages**

Codex writes its session data to the local file system, typically locating these artifacts within a standardized directory structure such as \~/.codex/sessions/YYYY/MM/DD/rollout-\*.jsonl. The overarching execution rules and environment parameters dictating this behavior are stored centrally in \~/.codex/config.toml.  
The utilization of JSON Lines (JSONL) is a highly optimized architectural choice for session logging. Because each line constitutes a distinct, valid JSON object, the file can be appended continuously during a live session. This append-only design means the file does not need to be locked, read entirely into memory, modified, and rewritten upon every tool execution. Furthermore, if a session terminates unexpectedly due to a kernel panic, a network timeout, or an accidental terminal closure, the integrity of all prior lines remains perfectly intact. This ensures high resilience for forensic auditing.  
This approach contrasts sharply with alternative storage backends observed in the ecosystem. For example, Google's Antigravity CLI utilizes SQLite databases containing length-delimited protobuf blobs (e.g., \~/.gemini/antigravity-cli/conversations/\*.db). While SQLite offers robust querying, extracting operational metadata from opaque protobuf blobs requires specialized decoders and schema knowledge, complicating the discovery and parsing process for third-party auditing tools. Codex's plaintext JSONL format is significantly more accessible for external ingestion pipelines.

### **3.2 Directed Acyclic Graph (DAG) Representation**

A sophisticated agentic session is rarely a linear progression of prompts and responses. As Codex explores solutions, it may attempt a tool call, receive a stack trace indicating an error, and branch off into a different reasoning path to attempt an alternative fix. To accurately represent this non-linear thought process and execution tree, the JSONL transcript functions as a Directed Acyclic Graph (DAG).  
Each line (or node) in the JSONL file contains a unique UUID and, crucially, a parentUuid property. The parentUuid points to the specific preceding message or state from which the current action derives. When a conversation branches—such as retrying a failed shell command or exploring alternative code architectures concurrently—each branch maintains its own chain of messages linked by these parent pointers.  
This topological structure allows offline visualization tools to reconstruct the exact tree of tool calls, prompt iterations, and environmental context. When the /compact command is utilized, or a session is resumed via /resume, the Codex engine traverses this graph to rebuild the active context window, identifying the active leaf node and tracing the parentUuid chain back to the root to reconstruct the valid conversation history, while safely pruning branches that did not yield successful outcomes.

### **3.3 The Semantic Gap: Volumetric Tracking vs. Financial Accounting**

While the rollout-\*.jsonl files contain an exhaustive historical record—including the precise raw text of prompts, the output of executed shell commands, the file paths accessed, and the raw token counts reported by the API—they possess a critical semantic limitation. The token information present in these files is strictly volumetric. The logs record the aggregate quantity of input and output tokens utilized per turn, but they do not attach pricing metadata or distinguish between token classes.  
This absence of pricing metadata creates a substantial gap for financial auditing. The cost of an LLM query is dynamically dependent on the specific model variant utilized (e.g., a mini model versus a flagship reasoning model) and, increasingly, on context caching economics. Without external reference tables linking a specific timestamp, model identifier, and token modality to a historical pricing API, parsing the JSONL files provides only an approximate proxy for computational effort, not financial cost. Consequently, while local files are unparalleled for behavioral and security auditing (answering *what* the agent did and *why*), they are insufficient in isolation for precise financial accounting (answering *how much* the action cost).

## **4\. Third-Party Analytics and Visualization Tools**

Given the limitations of native CLI commands and the raw nature of local JSONL files, independent developers and platform engineering teams increasingly rely on standalone third-party utilities. These tools parse local configurations and data stores to extract actionable intelligence, calculate costs retroactively, and project ambient visibility without interfering with the network path.

### **4.1 ccusage: Unified Local Log Parsing and Cost Calculation**

ccusage (Coding Agent CLI Usage Analysis) is a highly optimized, open-source command-line tool constructed in Rust and TypeScript. Its primary utility lies in its ability to parse the raw, unpriced token data scattered across local file systems (such as the JSONL rollout files generated by Codex) and retroactively calculate their precise financial value.  
Unlike web-based dashboards that require browser interaction, ccusage operates entirely locally within the terminal environment. It recursively scans the \~/.codex/ directories, reading historical token throughput from past sessions. By maintaining an internal, automatically updated snapshot of LLM pricing schemas (utilizing upstream configurations like LiteLLM), ccusage maps the historical token volumes to their respective dollar values.  
A critical advantage of ccusage is its granular token accounting. It explicitly distinguishes between cache creation tokens, cache read tokens, and standard input/output tokens. This is vital for accurate cost estimations, as reading a cached context window is significantly cheaper than processing raw input.  
The tool provides an array of analytical commands tailored for different temporal resolutions:

* ccusage codex daily: Aggregates and displays all detected Codex usage grouped by day, providing an immediate snapshot of recent developer velocity and spend.  
* ccusage weekly / ccusage monthly: Rolls up data into macro-level billing reports. These commands are essential for platform teams needing to cross-reference local developer activity against official corporate invoices.  
* ccusage session: Provides a highly granular breakdown of individual agentic runs. This view is indispensable for identifying outlier sessions where an agent may have become stuck in an expensive execution loop.

To support programmatic integration and continuous integration (CI) environments, ccusage supports structured JSON output (\--json), allowing its localized calculations to be ingested into broader enterprise data warehouses. Furthermore, it features a robust \--offline mode. This mode relies on pre-cached pricing data, guaranteeing that telemetry analysis can occur in air-gapped, zero-trust network environments, or during transit, without requiring external network connectivity.

### **4.2 SessionWatcher: Continuous Ambient Visibility**

While ccusage excels at on-demand, historical batch processing, SessionWatcher addresses the psychological and operational need for continuous, ambient visibility. Operating as a native macOS menu bar application, SessionWatcher extracts data from both the local file system and official API endpoints to project a live dashboard directly into the operating system's persistent interface.  
The fundamental friction of the built-in /status command is that it requires an active context switch—the developer must halt their thought process, interact with the CLI, and manually request the data. SessionWatcher eliminates this friction by providing an always-visible UI.  
The application surfaces several distinct metrics concurrently:

1. **Provider-Reported Limits:** It polls and displays the percentage of the account limit utilized and the exact reset times corresponding to OpenAI's internal usage caps.  
2. **Local Token Totals:** By monitoring the local session files dynamically, it updates total token throughput as the agent operates, providing real-time feedback on context bloat.  
3. **API-Equivalent Cost Estimation:** It translates raw throughput into estimated fiat costs. It is important to note that this represents the equivalent cost *if* the traffic were routed over a metered API; if the user is operating under a flat-rate ChatGPT subscription, the estimate serves as a metric of computational consumption velocity rather than a direct, actionable bill.

SessionWatcher effectively bridges the gap between the isolated terminal environment and the broader desktop workspace. By keeping metrics visible at all times, it ensures that a developer operating a full-auto background task remains cognitively tethered to the agent's resource consumption, vastly reducing the likelihood of accidental quota exhaustion.

| Observability Tool | Primary Interface | Data Source | Key Capabilities |
| :---- | :---- | :---- | :---- |
| /status **(Built-in)** | CLI / TUI Prompt | Current Session Memory | On-demand context pressure; Active model details. |
| /statusline **(Built-in)** | Persistent TUI Footer | Current Session Memory | Continuous in-terminal visibility of limits and tokens. |
| ccusage | CLI / Terminal Output | \~/.codex/ Local Files | Offline cost estimation; Cache economics; JSON export. |
| **SessionWatcher** | macOS Menu Bar | Local Files & API Polling | Ambient desktop visibility; API-equivalent cost tracking. |

## **5\. Network-Level Metering via Agentic Control Planes (ACP)**

The limitation of local file parsers is that they operate retroactively. For enterprise deployments managing dozens of developers utilizing autonomous agents, retroactive reporting is insufficient to prevent budget overruns. Relying solely on delayed dashboards is fundamentally incompatible with the risk profile of full-auto coding agents. To achieve real-time, enforceable financial governance in the absence of native OTLP, organizations employ metering proxies, commonly referred to as an Agentic Control Plane (ACP).

### **5.1 The Imperative for Live Proxy Metering**

The necessity for live, network-level metering is driven by three distinct operational realities:

1. **Runaway Execution Loops:** In /full-auto mode, a malfunctioning agent attempting to resolve a persistent compiler error can enter a recursive loop of executing a command, reading the error, and attempting a slightly modified fix. A script that runs unchecked can accumulate significant API charges rapidly. Cost visibility must surface in real-time to trigger automated circuit breakers, rather than appearing on an invoice hours or days later.  
2. **The Loop vs. Leaf Tax Attribution:** In complex agentic workflows, the vast majority of token consumption occurs in the "orchestration loop" (the agent reasoning about what to do next, parsing internal chain-of-thought, and re-reading the context) rather than in "leaf" execution (the actual output of functional code). Industry telemetry data indicates that approximately 89% of agent spend resides purely in the orchestration loop. A singular token total provided at the end of a session offers no diagnostic value; granular, per-call telemetry is required to attribute spend accurately and identify inefficient orchestration logic.  
3. **Dynamic Cache Economics:** As previously noted, input tokens are not priced equally. Modern LLM APIs implement sophisticated prompt caching, where recently processed input tokens (such as a large, static underlying codebase loaded into the context) are billed at a fraction of the standard rate on subsequent turns. A raw token counter aggregates these distinct modalities into a single integer, obscuring the actual financial impact. Two sessions with identical gross token counts can differ dramatically in cost depending on their cache hit rates. Live metering is required to definitively distinguish between expensive cache-creation queries and inexpensive cache-read queries.

### **5.2 Implementing the Interceptor Architecture**

The implementation of an ACP proxy is surprisingly lightweight from the client side, relying on simple configuration overrides. By modifying the \~/.codex/config.toml file, an administrator can define a custom model provider and override the default API endpoint. By setting the base\_url to point at the network proxy (e.g., http://telemetry.enterprise.internal/v1), every /responses call generated by Codex is intercepted before it reaches the public internet.  
Because the proxy sits transparently between the CLI and the OpenAI API, it possesses full visibility into the payload of every request and response. The architectural flow operates as follows:

1. Codex constructs a prompt containing the conversation history, tool outputs, and system instructions, and transmits it to the proxy endpoint.  
2. The proxy forwards the request to the official OpenAI API, preserving the original authentication headers (whether they belong to a ChatGPT subscription OAuth token or a dedicated API key).  
3. OpenAI processes the request and returns the response, which includes a highly detailed usage object embedded within the JSON payload. This object precisely delineates prompt\_tokens, completion\_tokens, and sub-categories like prompt\_tokens\_details (which isolates cached\_tokens).  
4. The proxy intercepts the response and parses this usage object in real-time. By multiplying the exact token counts by the current pricing schema for the specific model utilized in the request, the proxy calculates the exact micro-dollar cost of the individual call.  
5. The proxy logs this metric to an enterprise time-series database (or forwards it via OTLP to a central collector like Datadog) and returns the unmodified response payload back to the waiting Codex CLI.

This proxy architecture effectively decouples the *governance plane* from the *cost plane*. While the CLI's internal hooks monitor tool usage and file access locally on the developer's machine, the proxy handles all financial and token telemetry globally at the network layer. For environments requiring strict financial access controls, the proxy can be configured to enforce hard budget limits. If a developer's session exceeds a predefined daily dollar threshold, the proxy can return an HTTP 429 (Too Many Requests) or a synthetic 401 (Unauthorized), thereby terminating the agent's execution instantly and preventing further financial liability.

## **6\. Official Usage Dashboards and Authentication Planes**

A pervasive source of confusion in governing Codex deployments is the dichotomy between the various official OpenAI usage dashboards. Accurate telemetry and quota tracking require an explicit understanding of how the CLI traffic is authenticated, as the authentication method dictates the billing surface, the applicable rate limits, and the dashboards where the data ultimately resides.

### **6.1 The Subscription Plane vs. The API Plane**

Codex traffic fundamentally falls into one of two categories: subscription-based access or metered API access. The observability tools and rate limits differ drastically between the two modalities.

1. **The Subscription Plane:** If the developer authenticates the Codex CLI using a ChatGPT Plus or Team plan (via an OAuth sign-in flow), the usage does not incur per-token micro-charges. Instead, it is governed by dynamic, account-specific capacity limits. Tracking this usage is performed via the dedicated URL: chatgpt.com/codex/settings/usage. This dashboard, along with the in-CLI /status command, reports usage as a percentage of a rolling allowance (historically a defined five-hour window, though specific constraints dynamically shift based on aggregate server load, account tier, and task complexity). Crucially, there is no dollar meter on this surface, because the computational cost is sunk into the fixed monthly subscription fee.  
2. **The Metered API Plane:** Conversely, if the CLI is authenticated using a traditional OpenAI API key, every interaction is metered and billed directly to the organization's corporate account balance. This usage is completely invisible on the ChatGPT settings page. Instead, it must be tracked at the developer portal: platform.openai.com/usage. This dashboard provides organizational and project-level aggregates of API spend across all endpoints.

| Authentication Method | Primary Dashboard | Billing Model | In-Session Limit Indicator |
| :---- | :---- | :---- | :---- |
| **ChatGPT OAuth** | chatgpt.com/codex/settings/usage | Flat-rate subscription. | Percentage of capacity & Reset timer (via /status). |
| **OpenAI API Key** | platform.openai.com/usage | Pay-as-you-go per token. | API Quota Exhaustion (429 errors); Network budget limits. |

### **6.2 The Perils of Dashboard Dependency**

Relying exclusively on official web dashboards poses significant operational risks for engineering teams managing autonomous agents. The OpenAI Platform dashboard is designed for high-level aggregate billing, not real-time forensic debugging or granular developer tracking. Usage data is typically delayed (often by hours), and it is aggregated broadly by model type and day.  
Most critically, the platform dashboard lacks contextual attribution. It is impossible to look at platform.openai.com/usage and determine *which* specific Codex CLI session, *which* Git repository, or *which* specific agent prompt generated a massive spike in costs. This lack of granularity underscores why the external proxy (ACP) or third-party log parsers (ccusage) are mandatory for enterprise deployments. A sudden surge of $150 in API spend could be ten developers executing standard architectural reviews across multiple repositories, or it could be a single developer whose agent became caught in a malfunctioning recursive loop on a Friday afternoon. The official dashboard cannot differentiate between the two scenarios; local telemetry parsing and network proxy logs uniquely possess the contextual metadata required to solve that forensic equation.

## **7\. Advanced DevSecOps Implications: Security and Data Redaction**

Observability is fundamentally an exercise in risk management and compliance. While the preceding sections focused heavily on financial optimization, context window efficiency, and workflow visibility, the telemetry emitted by—or extracted from—Codex sessions forms the critical evidentiary basis for security auditing.

### **7.1 The Evidence Layer of Autonomous Actions**

When a Codex CLI agent is granted auto-edit or full-auto permissions, it acts as a highly privileged entity on the developer's workstation. It can read source code, execute complex bash scripts, compile software, interact with Git version control, and theoretically interface with sensitive databases or proprietary network endpoints. In an enterprise setting governed by zero-trust architectures and SOC2/ISO compliance frameworks, every automated action must be logged, verifiable, and attributable to a specific human operator.  
The observability stack acts as the evidence layer for these deployments. While pre-execution security is handled by the governance plane—specifically CLI hooks and file-system sandbox controls that define what the agent *is allowed* to do—the telemetry pipeline must record what the agent *actually requested* to do, and the outcomes of those governance decisions.  
If a Codex session attempts to access an unauthorized repository and is blocked by a local script hook, the failure must be logged. Because Codex does not natively push these granular security events to a centralized SIEM (Security Information and Event Management) system via OTLP, security teams must orchestrate the ingestion of the local \~/.codex/sessions/\*.jsonl files. Forwarding agents (such as Fluentd, Promtail, or the Splunk Universal Forwarder) must be configured on developer workstations to continuously tail the JSONL rollouts, parse the DAG structure, extract tool execution payloads, and forward them to a secure, immutable log repository.

### **7.2 Data Privacy and Payload Redaction**

A paramount concern in LLM telemetry is the inadvertent exfiltration of highly sensitive data through the observability pipeline itself. The prompts sent to Codex, the files it reads, and the shell errors it processes frequently contain proprietary source code, hardcoded credentials (if accidentally present in the environment), and personally identifiable information (PII). A poorly configured telemetry pipeline can inadvertently become a massive data breach vector.  
When deploying an external metering proxy (ACP) or configuring a log-forwarding agent for the JSONL files, security teams must implement rigorous data minimization and redaction policies. The proxy intercepting the /responses traffic must be explicitly configured to drop the messages array (which contains the raw text of the conversation) and forward only the metadata headers and the statistical usage object to the telemetry backend.  
Similarly, if local JSONL files are ingested into a corporate SIEM, the forwarding agent must apply strict regex-based redaction to strip out source code blocks and potential secret patterns while preserving the structural operational metadata (timestamps, tool names invoked, execution durations, and exit codes). The fundamental goal is to achieve total operational observability—knowing exactly what tools the agent invoked, how much time it spent waiting on API responses, and how much context it utilized—without aggregating the organization's raw intellectual property into an observability dashboard that was not architecturally designed for high-security data storage.

## **8\. Synthesis and Strategic Recommendations**

Observability in the context of autonomous coding agents is not a static configuration feature; it is an active, multi-disciplinary operational requirement spanning engineering, finance, and security domains. The telemetry environment surrounding the OpenAI Codex CLI is characterized by a deliberate segmentation of concerns, requiring platform teams to stitch together disparate tools to achieve a cohesive picture.  
Real-time tactical state is governed interactively via specialized TUI slash commands (/status, /compact, /mode), allowing developers to manage context pressure dynamically. Permanent historical records are delegated to local JSONL Directed Acyclic Graphs, providing an immutable audit trail of agent behavior that is highly resilient to session crashes.  
However, the complete absence of native OpenTelemetry (OTLP) integration and direct in-session financial accounting creates a distinct structural challenge for cost control, particularly given the opaque economics of context caching and the high token consumption inherent to agentic orchestration loops. Consequently, organizations must externalize their financial and security telemetry.  
A mature, enterprise-grade DevSecOps deployment must integrate multiple layers to provide comprehensive visibility:

1. **Developer Empowerment:** Engineers must be actively trained to utilize /statusline to maintain ambient awareness of context degradation and employ /compact aggressively to manage token bloat. Optional ambient tools like SessionWatcher can be deployed to reduce the cognitive load of manual tracking.  
2. **Local Analytical Parsing:** Repositories should include CI/CD or local scripts that periodically execute ccusage codex weekly \--json to generate automated, cache-aware cost reports for the project. These localized reports ensure developers are quantitatively aware of their LLM resource footprint.  
3. **Network Governance:** All API-authenticated Codex traffic should be mandatorily routed through an internal Agentic Control Plane proxy. This centralized chokepoint is the only mechanism capable of providing live, per-developer financial metering, attribution, and the ability to instantly sever API access if anomalous, high-velocity loop behavior is detected.  
4. **Security Integration:** Workstation endpoint management tools must tail the local JSONL session files, parse out security-relevant tool executions, apply rigorous data redaction to strip source code, and forward the structural security events to the central SOC.

By layering these independent tracking modalities—from the interactive CLI prompt to the network edge—systems architects can fully leverage the autonomous capabilities of Codex while maintaining absolute, verifiable control over its financial boundaries and security posture.  
