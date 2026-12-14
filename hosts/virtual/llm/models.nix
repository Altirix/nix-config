# LiteLLM's model_list (modules/services/litellm). model_name is what clients ask for. Claude Code asks for its
# tier names, so a client maps them with ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL to the names here.
let
  openrouter = name: model: {
    model_name = name;
    litellm_params = {
      model = "openrouter/${model}";
      api_key = "os.environ/OPENROUTER_API_KEY";
    };
  };
in
[
  # Starting set, change freely: cheap models to take load off a Claude subscription.
  (openrouter "qwen3-coder" "qwen/qwen3-coder")
  (openrouter "deepseek" "deepseek/deepseek-chat")
  (openrouter "glm" "z-ai/glm-4.6")
]
