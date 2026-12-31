import Foundation
import ProjectKit

/// Where the list of the person's GitHub repositories stands.
public enum RepositoryList: Equatable {
    case idle
    case loading
    case loaded([GitHubRepository])
    /// No `gh`, and not signed in with GitHub either.
    case notConnected
    /// `gh` is installed but not signed in.
    case signedOut
    case failed(String)
}

/// A repository OpenConvoy is cloning, or failed to clone.
public enum CloneState: Equatable {
    case cloning
    case failed(String)
}

/// GitHub repositories in projects: listing what the person can reach, and
/// cloning what they pick.
extension ProjectsModel {
    /// Reads the person's repositories through `gh`, once unless `force`.
    public func loadGitHubRepositories(force: Bool = false) {
        if isDemo {
            githubRepositories = .loaded(Demo.repositories())
            return
        }
        switch githubRepositories {
        case .loading: return
        case .loaded where !force: return
        default: break
        }
        let mode = GitHubAccess.mode()
        if case .none = mode {
            githubRepositories = .notConnected
            return
        }
        githubRepositories = .loading
        Task {
            if case .cli = mode, case .signedOut = await GitHostStatus.check(.github) {
                self.githubRepositories = .signedOut
                return
            }
            do {
                self.githubRepositories = .loaded(try await GitHubRepositories.list())
            } catch {
                self.githubRepositories = .failed(error.localizedDescription)
            }
        }
    }

    /// Clones `owner/name` in the background, unless it is already there or
    /// on its way. Threads clone anything still missing when they start, so
    /// this only gets it ready sooner.
    public func cloneRepository(_ fullName: String) {
        guard !isDemo, clones[fullName] != .cloning else { return }
        let folder = GitHubRepositories.folder(for: fullName)
        guard !GitRepository.isRepository(folder) else { return }
        clones[fullName] = .cloning
        Task {
            do {
                try await GitHubRepositories.clone(fullName)
                self.clones[fullName] = nil
            } catch {
                self.clones[fullName] = .failed(error.localizedDescription)
            }
        }
    }

    /// Where a project folder stands, for the folder lists: nil for one
    /// that is ready to use.
    func cloneNote(for folder: String) -> String? {
        guard let fullName = GitHubRepositories.fullName(ofFolder: folder) else { return nil }
        switch clones[fullName] {
        case .cloning: return "Cloning…"
        case .failed(let message): return "Clone failed: \(message)"
        case nil:
            if isDemo || GitRepository.isRepository(folder) { return nil }
            return "Not cloned yet. It clones when a thread starts."
        }
    }
}
