package module

options: {}

file: home: {
		".config/opencode/opencode.json": {
			type: "json"
			values: {
				"$schema": "https://opencode.ai/config.json"
				theme:     "modot"
				model: "aperture/deepseek_coding_flash"
				plugin: ["opencode-gemini-auth"]
				// V2 plugin: pulls the aperture model list at runtime (see plugins/).
				plugins: ["./plugins/aperture-models"]
				// Browse: drives the real browser (your tabs/logins) through the
				// Chromium extension. Runs via bunx (modot lazy tool `bun`) so there
				// is no global install and a fresh machine only needs `modot home apply`.
				// Bump the version here; `--bun` makes bun run the Node launcher.
				mcp: {
					servers: {
						browse: {
							type: "local"
							command: [
								"\(runtime.home)/.local/share/modot/shim/lazy/bun",
								"--bun",
								"x",
								"@opencode/browse@0.1.1",
								"mcp",
							]
							environment: {
								OPENCODE_BROWSER_AUTO_UPDATE: "off"
							}
						}
					}
				}
				provider: {
					aperture: {
						npm:  "@ai-sdk/openai-compatible"
						name: "Aperture"
						options: {baseURL: "https://ai.stargazer-shark.ts.net/v1"}
						models: {
							for _, model in ["qwen3.5-9b", "cyber-tiel-coder-35b", "bonsai-2-27b", "deepseek-v4.1-flash-1017", "deepseek_coding_flash"] {
								"\(model)": { name: model }
							}
						}
						
					}
				}
			}
		}
		".config/opencode/plugins/aperture-models/index.ts": {
			type: "text"
			values: {
				content: """
					// Pulls the live model inventory from the aperture gateway into the `aperture`
					// provider, so new models show up in /models without editing config.
					//
					// OpenCode discovers models automatically only for Ollama, LM Studio, vLLM and
					// Azure. A generic OpenAI-compatible gateway needs a provider transform, which
					// is what this plugin registers. It refreshes on a timer and keeps models that
					// are configured by hand, because some aliases are served but not advertised.
					import { Model, Plugin, Provider } from "@opencode/plugin"

					type ApertureRates = {
					  input?: string
					  output?: string
					  input_cache_read?: string
					  input_cache_write?: string
					}

					type ApertureModel = {
					  id: string
					  display_name?: string
					  context_window_tokens?: number
					  max_output_tokens?: number
					  supported_endpoints?: string[]
					  metadata?: { provider?: { id?: string } }
					  pricing?: ApertureRates & { tiers?: { above_input_tokens: number; rates: ApertureRates }[] }
					}

					const DEFAULTS = {
					  provider: "aperture",
					  baseURL: "https://ai.stargazer-shark.ts.net/v1",
					  refreshSeconds: 300,
					  // aperture advertises the catalog max (262144 for qwen4-35b-a3b) even where the
					  // route rejects anything above 64000, so clamp what OpenCode asks for.
					  maxOutputTokens: 32000,
					  // Optional allowlist of aperture provider groups (metadata.provider.id).
					  groups: [] as string[],
					}

					// aperture prices are USD per token; OpenCode stores USD per million tokens.
					const money = (value: string | undefined) => {
					  if (value === undefined) return 0
					  const n = Number(value)
					  return Number.isFinite(n) ? Math.round(n * 1e6 * 1e6) / 1e6 : 0
					}

					export default Plugin.define({
					  id: "aperture.models",
					  async setup(ctx) {
					    const options = { ...DEFAULTS, ...(ctx.options ?? {}) } as typeof DEFAULTS
					    const providerID = Provider.ID.make(options.provider)
					    const base = options.baseURL.endsWith("/") ? options.baseURL : options.baseURL + "/"
					    const url = new URL("models", base).toString()

					    const toModel = (m: ApertureModel) => {
					      const source = Model.Info.default(providerID, Model.ID.make(m.id))
					      const pricing = m.pricing
					      return {
					        ...source,
					        name: m.display_name ?? m.id,
					        limit: {
					          context: m.context_window_tokens ?? source.limit.context,
					          output: Math.min(m.max_output_tokens ?? source.limit.output, options.maxOutputTokens),
					        },
					        cost: [
					          {
					            input: money(pricing?.input),
					            output: money(pricing?.output),
					            cache: { read: money(pricing?.input_cache_read), write: money(pricing?.input_cache_write) },
					          },
					          ...(pricing?.tiers ?? []).map((tier) => ({
					            tier: { type: "context" as const, size: tier.above_input_tokens },
					            input: money(tier.rates?.input),
					            output: money(tier.rates?.output),
					            cache: { read: money(tier.rates?.input_cache_read), write: money(tier.rates?.input_cache_write) },
					          })),
					        ],
					      }
					    }

					    const fetchModels = async () => {
					      const response = await fetch(url, { signal: AbortSignal.timeout(30_000) })
					      if (!response.ok) throw new Error(`${url} -> HTTP ${response.status}`)
					      const body = (await response.json()) as { data: ApertureModel[] }
					      const groups = new Set(options.groups)
					      return body.data
					        .filter((m) => m.supported_endpoints?.includes("/v1/chat/completions"))
					        .filter((m) => groups.size === 0 || groups.has(m.metadata?.provider?.id ?? ""))
					        .map(toModel)
					    }

					    let discovered = await fetchModels()

					    await ctx.provider.transform((editor) => {
					      const current = editor.get(providerID)
					      if (!current) {
					        editor.add({
					          info: {
					            ...Provider.Info.empty(providerID),
					            name: "Aperture",
					            activation: "enabled",
					            package: "@opencode/ai/providers/openai-compatible",
					            settings: { baseURL: options.baseURL } as never,
					          },
					          models: discovered,
					        })
					        return
					      }
					      const discoveredIDs = new Set(discovered.map((m) => m.id as string))
					      const configured = [...current.models.values()].filter((m) => !discoveredIDs.has(m.id as string))
					      editor.models.set(providerID, [...configured, ...discovered])
					    })

					    const timer = setInterval(() => {
					      void (async () => {
					        try {
					          discovered = await fetchModels()
					          await ctx.provider.reload()
					        } catch (error) {
					          console.error(`[aperture.models] refresh failed: ${error}`)
					        }
					      })()
					    }, options.refreshSeconds * 1000)

					    return () => clearInterval(timer)
					  },
					})
					""" + "\n"
			}
		}
	}
