import Foundation
import GitPanelCore

/// A repository Corc can't make copies of, by kind. A copy goes next to the repository's main
/// worktree, whose shared Git folder is `<main worktree>/.git`; none of these has one.
public enum UnsupportedRepositoryKind: Equatable, Sendable {
  /// The folder is a bare repository, or a folder inside one.
  case bareRepository
  /// The folder uses a bare repository through a `.git` file (the `proj/.bare` layout), or sits in
  /// such a folder. Its checkouts are other folders.
  case usesBareRepository
  /// Its Git data is in its superproject.
  case submodule
  /// A linked checkout (`git worktree add`) of a bare repository.
  case checkoutOfBareRepository
  /// The shared Git folder is somewhere else: `git init --separate-git-dir`, a hand-written `.git`
  /// file, a linked `.git` folder.
  case gitDataElsewhere

  /// One sentence naming the kind: the Own-copy error and the Playbooks window start with it.
  public var sentence: String {
    switch self {
    case .bareRepository: "This is a bare Git repository, with no checked-out files."
    case .usesBareRepository: "This folder uses a bare Git repository, and is not a checkout of it."
    case .submodule: "This folder is a Git submodule."
    case .checkoutOfBareRepository: "This folder is a checkout of a bare Git repository."
    case .gitDataElsewhere: "This repository keeps its Git data in another folder."
    }
  }

  /// Which kind `folder` is, from git's own facts. Only for a folder git calls bare, or one whose
  /// shared Git folder is not `<toplevel>/.git`. `output` runs one read-only git command in a folder
  /// and gives its output without the trailing newline; nil when git failed.
  public static func of(
    _ folder: URL, output: (_ arguments: [String], _ folder: URL) async -> String?
  ) async -> UnsupportedRepositoryKind {
    if await output(GitCommand.isBareRepository(), folder) == "true" {
      guard let gitDir = await output(GitCommand.absoluteGitDir(), folder) else { return .bareRepository }
      let (path, git) = (PathIdentity.canonical(folder.path), PathIdentity.canonical(gitDir))
      return path == git || path.hasPrefix(git + "/") ? .bareRepository : .usesBareRepository
    }
    if let superproject = await output(GitCommand.showSuperprojectWorkingTree(), folder), !superproject.isEmpty {
      return .submodule
    }
    if let common = await output(GitCommand.gitCommonDir(), folder),
      await output(GitCommand.isBareRepository(), URL(fileURLWithPath: common, isDirectory: true)) == "true"
    {
      return .checkoutOfBareRepository
    }
    return .gitDataElsewhere
  }
}
