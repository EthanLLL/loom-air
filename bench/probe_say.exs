# keep_listening and `say` (2026-12-06): one heard line after the greeting, per case, on the production prompt and
# tools of a tenant (TENANT, default the default tenant). Nothing runs: prints what the model would speak and call.
#   mix run --no-start bench/probe_say.exs [runs]
for app <- [:finch, :jason, :aws_signature], do: Application.ensure_all_started(app)
{:ok, _} = Finch.start_link(name: Air.Finch)
id = System.get_env("TENANT") || Air.Config.default_tenant()
{:ok, t} = Air.Config.tenant(id)
system = Air.Operator.system(t, Air.Memory.read(id))
tools = Air.Operator.tools()
runs = String.to_integer(List.first(System.argv()) || "2")

start = """
<call_started/>
<sessions>
- a_1 「Loom」 idle, just now
- a_2 「SFDC」 idle, 1 d ago
- a_3 「家庭日程」 idle, 3 d ago
</sessions>
"""

cases = [
  "明天帮我安排一下，嗯，就是",
  "我想让你帮我记几件事，第一个是",
  "明天下午三点的会挪到四点，然后还有",
  "今天天气怎么样",
  "家庭日程那个会话现在进度怎么样",
  "帮我在 Loom 里开个新会话，查一下广州下周的天气",
  "好啦，就这样，拜拜",
  "你今天心情怎么样"
]

for heard <- cases, _ <- 1..runs do
  messages = [
    %{role: "user", content: [%{text: start}]},
    %{role: "assistant", content: [%{text: "喂，怎么啦？"}]},
    %{role: "user", content: [%{text: "<heard>#{heard}</heard>"}]}
  ]

  body = %{system: [%{text: system}], messages: messages, toolConfig: %{tools: tools}, inferenceConfig: %{maxTokens: 2000},
    additionalModelRequestFields: %{thinking: %{type: "adaptive"}, output_config: %{effort: "low"}}}

  out =
    case Air.Bedrock.converse(body, "probe", model: "us.anthropic.claude-sonnet-5-5") do
      {:ok, %{"output" => %{"message" => %{"content" => c}}}} ->
        Enum.flat_map(c, fn
          %{"text" => x} -> ["text「#{String.trim(x)}」"]
          %{"toolUse" => u} -> ["#{u["name"]} #{Jason.encode!(u["input"])}"]
          _ -> []
        end) |> Enum.join(" | ")
      {:error, e} -> "ERROR " <> String.slice(e, 0, 300)
    end

  IO.puts("#{heard}\n    → #{out}")
end
