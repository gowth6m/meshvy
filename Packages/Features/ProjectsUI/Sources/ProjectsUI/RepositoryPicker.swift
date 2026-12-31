import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Picks GitHub repositories for a project, like Claude projects' repository
/// picker: the person's repositories through `gh`, searchable, most recently
/// pushed first. Pasting `owner/name` or a GitHub link adds one that isn't
/// in the list, such as someone else's public repository.
struct RepositoryPicker: View {
    var model: ProjectsModel
    /// `owner/name` of the repositories the project already has.
    var added: Set<String>
    /// Adds the repository, or removes it when it is already added.
    var onToggle: (String) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var addedLowercased: Set<String> { Set(added.map { $0.lowercased() }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Add GitHub repositories").font(Theme.ui(13.5, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    model.loadGitHubRepositories(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise").font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Load the list again")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                TextField("Search, or paste owner/repo", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(13))
                    .focused($searchFocused)
                    .onSubmit(submit)
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(searchFocused ? Theme.accent : Theme.hairline, lineWidth: searchFocused ? 1.5 : 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider().overlay(Theme.hairline)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider().overlay(Theme.hairline)

            Text("Each one is cloned once on this Mac. Every thread gets its own worktree of it, from the newest default branch.")
                .font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .frame(width: 420, height: 460)
        .background(Theme.surfaceSunken)
        .onAppear {
            model.loadGitHubRepositories()
            searchFocused = true
        }
    }

    @ViewBuilder private var content: some View {
        switch model.githubRepositories {
        case .idle, .loading:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading your repositories…").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.top, 60)
        case .noCLI:
            message("The GitHub CLI isn't installed.",
                    detail: "OpenConvoy reaches GitHub through gh, signed in as you. Install it, then sign in.") {
                Button("Get the GitHub CLI") { NSWorkspace.shared.open(GitHost.github.installURL) }
            }
        case .signedOut:
            message("Sign in to GitHub",
                    detail: "gh isn't signed in yet. Sign in in Terminal, then load the list again.") {
                HStack(spacing: 8) {
                    Button("Sign in…") { model.signIn(.github) }
                    Button("Try again") { model.loadGitHubRepositories(force: true) }
                }
            }
        case .failed(let error):
            message("Couldn't load your repositories", detail: error) {
                Button("Try again") { model.loadGitHubRepositories(force: true) }
            }
        case .loaded(let repositories):
            list(repositories)
        }
    }

    private func message(_ title: String, detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.ui(13, .medium)).foregroundStyle(Theme.textPrimary)
            Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions().controlSize(.small).padding(.top, 4)
            if let pasted {
                pastedRow(pasted).padding(.top, 10)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 48)
    }

    /// What the search names, when it reads as `owner/name` that the list
    /// doesn't have.
    private var pasted: String? {
        guard let fullName = GitHubRepositories.fullName(from: query) else { return nil }
        if case .loaded(let repositories) = model.githubRepositories,
           repositories.contains(where: { $0.fullName.lowercased() == fullName.lowercased() }) {
            return nil
        }
        return fullName
    }

    private func matches(_ repositories: [GitHubRepository]) -> [GitHubRepository] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty, pasted == nil else { return repositories }
        return repositories.filter { repository in
            let text = (repository.fullName + " " + repository.description).lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    private func list(_ repositories: [GitHubRepository]) -> some View {
        let shown = matches(repositories)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let pasted { pastedRow(pasted).padding(.horizontal, 6).padding(.top, 6) }
                ForEach(shown) { repository in
                    RepositoryRow(repository: repository, isAdded: addedLowercased.contains(repository.fullName.lowercased())) {
                        onToggle(repository.fullName)
                    }
                }
                if shown.isEmpty && pasted == nil {
                    Text(repositories.isEmpty ? "Your account has no repositories yet." : "No repository matches “\(query)”.")
                        .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func pastedRow(_ fullName: String) -> some View {
        let isAdded = addedLowercased.contains(fullName.lowercased())
        return Button {
            onToggle(fullName)
            query = ""
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(Theme.ui(14)).foregroundStyle(isAdded ? Theme.accent : Theme.textSecondary)
                Text(isAdded ? "\(fullName) is added" : "Add \(fullName)")
                    .font(Theme.ui(13, .medium)).foregroundStyle(Theme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    /// Return adds what was pasted, or the only match.
    private func submit() {
        if let pasted {
            onToggle(pasted)
            query = ""
        } else if case .loaded(let repositories) = model.githubRepositories {
            let shown = matches(repositories)
            if shown.count == 1 { onToggle(shown[0].fullName) }
        }
    }
}

private struct RepositoryRow: View {
    var repository: GitHubRepository
    var isAdded: Bool
    var toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isAdded ? "checkmark.square.fill" : "square")
                    .font(Theme.ui(14))
                    .foregroundStyle(isAdded ? Theme.accent : Theme.textTertiary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        (Text(repository.owner + "/").foregroundStyle(Theme.textSecondary)
                            + Text(repository.name).foregroundStyle(Theme.textPrimary).fontWeight(.medium))
                            .font(Theme.ui(13))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if repository.isPrivate { tag("Private", icon: "lock.fill") }
                        if repository.isFork { tag("Fork", icon: nil) }
                        if repository.isArchived { tag("Archived", icon: nil) }
                    }
                    if !repository.description.isEmpty {
                        Text(repository.description).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let pushed = repository.pushedAt {
                    Text(UsageFormat.relative(pushed)).font(Theme.ui(11)).foregroundStyle(Theme.textTertiary)
                        .monospacedDigit()
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .padding(.horizontal, 6)
        .help(isAdded ? "Remove from the project" : "Add to the project")
    }

    private func tag(_ text: String, icon: String?) -> some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(Theme.ui(8)) }
            Text(text).font(Theme.ui(10, .medium))
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(Capsule().fill(Theme.fill))
    }
}

/// The project's repositories and folders, as `owner/name` for the ones
/// added from GitHub: what a picker counts as already added.
extension ProjectSettings {
    var githubRepositories: Set<String> {
        Set(folders.compactMap { GitHubRepositories.fullName(ofFolder: $0) })
    }
}

/// Adds `owner/name` to a list of folders as its clone's folder, or takes it
/// out when it is there, and starts the clone.
@MainActor
func toggleRepository(_ fullName: String, in folders: inout [String], model: ProjectsModel) {
    let lower = fullName.lowercased()
    if let index = folders.firstIndex(where: { GitHubRepositories.fullName(ofFolder: $0)?.lowercased() == lower }) {
        folders.remove(at: index)
        return
    }
    folders.append(GitHubRepositories.folder(for: fullName))
    model.cloneRepository(fullName)
}
