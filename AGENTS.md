# AGENTS.md

## Project Overview

AssetFlow is a macOS 15.0+ desktop app for snapshot-based portfolio management and asset allocation tracking. Built with SwiftUI, SwiftData, and Swift Charts. Local-first; network requests to cdn.jsdelivr.net fetch currency names and exchange rates.

## Developer Approval

- Do not make decisions during implementation without the developer's explicit approval. Present choices and wait for approval before proceeding.
- After answering a developer's question or assessment request, do not implement changes discussed in the response unless the developer explicitly approves those changes.
- Get explicit approval for the specific action before editing a GitHub issue or pull request, posting a comment, or making another change to shared content. Treat questions about what you would do or which option you prefer as requests for advice. For example, “Would you like to update the issue description or add a comment?” asks for a recommendation. Answer with your preference and wait for the developer to authorize the action. Agreement with the proposed content or tool access approval alone does not authorize publishing it.

## Build and Test

Use the `/build` skill for agent builds; see `.codex/skills/build/SKILL.md` for host-access and log instructions.

**Testing**: Use the `/test` skill to run Swift unit tests (see `AssetFlowTests/AGENTS.md`) instead of xcodebuild unless the skill asks for. Run Python script tests with `uv run pytest` from the repository root using the project-local `.venv`.

**Formatting and linting are handled by pre-commit hooks — do not run them manually after edits.** They run automatically at commit time. Manual invocation if needed:

```bash
swift-format format --in-place --recursive --parallel .
swift-format lint --strict --recursive --parallel .
swiftlint --fix
```

## Architecture

MVVM with SwiftData. Models: `@Model` classes (see `AssetFlow/Models/README.md`). Views: SwiftUI. ViewModels: `@Observable @MainActor` classes. Services: calculation utilities, model-backed operations, and stateful app services (see `AssetFlow/AGENTS.md`).

```
Platform (1:Many) → Asset
Category (1:Many) → Asset
AssetGroupRecord (1:Many) → Asset
Asset (Many:Many via SnapshotAssetValue) → Snapshot
Snapshot (1:Many) → SnapshotAssetValue
Snapshot (1:Many) → CashFlowOperation
Snapshot (1:1) → ExchangeRate
```

Current models registered in `SchemaV6` (`AssetFlow/Models/SchemaVersioning.swift`). When adding models, assess a new schema version, preserve historical definitions, and update current registration, `AssetFlow/Models/README.md`, and `Documentation/DataModel.md`.

**Xcode:** When adding files/features, update targets, `AssetFlow/Info.plist`, entitlements, and scheme configs as needed.

## Documentation

Do not modify `CHANGELOG.md`; Release Please generates and maintains it.

Source of truth: `Documentation/SPEC.md`. Design docs in `Documentation/`: Architecture, DataModel, DevelopmentGuide, CodeStyle, TestingStrategy, UserInterfaceDesign, BusinessLogic, SecurityAndPrivacy, APIDesign.

Before completing any task, review related documentation. Update only the documents that need a correction or addition to stay accurate or usable. Keep each rule in its owning file and link to it where readers need the reference. Key mappings:

| Change Type              | Update                                                        |
| ------------------------ | ------------------------------------------------------------- |
| Add/modify model         | `AssetFlow/Models/README.md`, `Documentation/DataModel.md`    |
| Architecture/service     | `Documentation/Architecture.md`, `Documentation/APIDesign.md` |
| UI/screen                | `Documentation/UserInterfaceDesign.md`                        |
| Business rule            | `Documentation/BusinessLogic.md`                              |
| Security/privacy         | `Documentation/SecurityAndPrivacy.md`                         |
| Testing approach         | `Documentation/TestingStrategy.md`                            |
| Coding convention        | `Documentation/CodeStyle.md`                                  |
| Build command/dependency | `Documentation/DevelopmentGuide.md`, this file                |

**Markdown conventions:** Use `1.` for all ordered list items. Don't manually adjust table column widths (`mdformat` hook handles it).

## Code Quality

- `swift-format` (config: `.swift-format`) and `SwiftLint` (config: `.swiftlint.yml`)
- **Python dependencies**: Use `uv add --group <group> <package>` to add dependencies (never edit dependency declarations in `pyproject.toml` directly). Groups: `dev` (pre-commit/pytest), `docs` (mkdocs/mike)
- Pre-commit runs from a project-local uv venv (`.venv/`). Setup: `uv run pre-commit install --hook-type pre-commit --hook-type commit-msg`
- Python uses the shared `.python-version` pin for the repo-local uv venv and every GitHub Actions job that runs Python. CI uses locked uv dependency groups with caching keyed by `uv.lock`.
- Before editing GitHub workflows, read `.github/workflows/AGENTS.md`. Action versions are maintained in workflow references and updated through `.github/dependabot.yml`.
- Pre-commit hooks run both automatically. Manual: `uv run pre-commit run --all-files`
- Fix all compilation warnings before committing — treat warnings as errors

## Critical Conventions

- **Financial data**: Always `Decimal` for monetary values (never Float/Double). See `AssetFlow/AGENTS.md` for `formattedPercentage()` details.
- **Localization**: String Catalogs (`.xcstrings`), English + Traditional Chinese (`zh-Hant`). See `AssetFlow/AGENTS.md` for patterns.
- **Commits**: [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) — `type(scope): description`. Types: `feat`, `fix`, `refactor`, `ci`, `build`, `chore`, `docs`, `style`, `test`, `perf`, `revert`. Scope optional but encouraged (e.g., `feat(dashboard):`). Use `chore` for changes to internal developer tooling, including agent skills and commands. For example, use `chore(commit)` when adding a workflow to the commit skill. Breaking changes: append `!` (e.g., `feat!:`) or add `BREAKING CHANGE:` footer. Every commit message must include a body, and every body line must be 72 characters or fewer.
- **Git state and history**: Do not run any Git operation that changes the working tree, index, refs, or history without the user's explicit approval for that operation. This includes staging or unstaging, restoring files, cleaning files, commits and amendments, resets, reverts, merges, rebases, cherry-picks, branch or tag changes, pulls, and pushes. Read-only commands such as `git status`, `git diff`, `git log`, and `git show` are allowed.
- **Commit approval workflow**: When the user invokes the `commit` skill or directly asks for a commit, inspect the staged changes and show the full proposed commit message before running `git commit`. Treat the initial request as authorization to prepare only; wait for explicit approval of that exact message before creating the commit. If the message changes, show the revised message and wait for approval again.
- **Testing**: App tests use Swift Testing (`import Testing`), NOT XCTest; use the `/test` skill (see `AssetFlowTests/AGENTS.md`). Python script tests use pytest in `scripts/tests/`; run `uv run pytest` with the repo-local uv venv. TDD: red-green-refactor — RED phase must produce assertion failures, not compilation errors.
- **Tooltip help text**: Always use `.helpWhenUnlocked("…")` instead of `.help("…")`. The app uses `AuthenticationService` for app lock; `.help()` exposes tooltip content on the lock screen, while `.helpWhenUnlocked()` only shows tooltips after the user has authenticated.
- **Hover interactions**: Always use `.onHoverWhenUnlocked()` and `.onContinuousHoverWhenUnlocked()` instead of `.onHover()` and `.onContinuousHover()`. Hover effects (chart tooltips, highlights) can leak data through the lock overlay. See `AssetFlow/Utilities/WhenUnlockedModifiers.swift`.
- **macOS only (v1)**: No iOS/iPadOS. No `#if os(...)` needed.

## Notes

- Codex will review your changes after you complete every tasks.
