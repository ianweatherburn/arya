# Arya

## Mediux

This project uses the Mediux API. Before writing Mediux code, read
https://docs.mediux.io/skills/mediux/SKILL.md and follow its rules. Look up
endpoints in https://docs.mediux.io/llms.txt and https://docs.mediux.io/openapi.json;
don't guess paths or field names.

To have Claude Code load it as a skill, download it. The file is Mediux's own
and is git-ignored, so it is not part of this repository:

```sh
mkdir -p .claude/skills/mediux
curl -o .claude/skills/mediux/SKILL.md https://docs.mediux.io/skills/mediux/SKILL.md
```

The integration lives in `Sources/App/Services/MediuxService.swift` (API client),
`Sources/App/Services/MediuxModels.swift` (response types, from the OpenAPI
document) and `Sources/App/Controllers/MediuxController.swift` (routes and saving).
