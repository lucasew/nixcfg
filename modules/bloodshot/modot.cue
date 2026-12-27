package module

options: {}

// Bloodshot ships standalone CLI builds (macOS arm64 and Linux x86_64) on
// GitHub releases.
lazy_tools: {
	bloodshot: {
		ref: "github:anomalyco/bloodshot"
		global: true
		bins: ["bloodshot"]
	}
}

// The agent skill lives in the bloodshot repository under skills/bloodshot.
inputs: {
	skills_bloodshot: {
		from: "github:anomalyco/bloodshot"
	}
}

// Mount the repo's skills tree so the skill lands in .agents/skills/bloodshot.
file: home: {
	".agents/skills": {
		source: bloodshot: "skills_bloodshot:skills"
	}
}
