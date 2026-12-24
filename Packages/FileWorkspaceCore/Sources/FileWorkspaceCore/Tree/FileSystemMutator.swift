import Foundation

/// A tree file operation that was refused fail-closed. Every case leaves the filesystem exactly as it
/// was — no partial or destructive write happens before the throw.
public enum FileMutationError: Error, Sendable, Equatable {
  /// The name is empty, contains a path separator, or is `.`/`..` — refused before touching disk.
  case invalidName(String)
  /// A file or folder already exists at the destination. Refused rather than overwritten.
  case destinationExists(URL)
  /// The source file/folder to rename, delete, or move does not exist.
  case sourceNotFound(URL)
  /// The move destination is not a directory.
  case destinationNotADirectory(URL)
  /// The item could not go to the Trash (a volume with no Trash, or the system refused). Nothing
  /// changed. The caller may offer a permanent delete as a separate, explicit second step.
  case cannotTrash(URL, reason: String)
  /// The item at this path is no longer the one the user chose (it was replaced or swapped since).
  /// Nothing was erased.
  case changedSinceChosen(URL)
}

/// Which item sits at a path: device and inode, read without following a link. Two reads differ when
/// the item was replaced between them.
public struct ItemIdentity: Equatable, Sendable {
  let device: Int64
  let inode: UInt64

  /// The identity of the entry at `url` (a link itself, not its target), or nil when nothing is there.
  public init?(of url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    device = Int64(info.st_dev)
    inode = UInt64(info.st_ino)
  }
}

/// Moves one item to the Trash. A seam: the app uses the system Trash; tests use a fake so no test
/// ever moves anything into the owner's real Trash.
public protocol ItemTrasher: Sendable {
  func trash(_ url: URL) throws
}

/// The macOS Trash. `trashItem` keeps the original location, so Finder's Put Back works.
public struct SystemTrasher: ItemTrasher {
  public init() {}
  public func trash(_ url: URL) throws {
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
  }
}

/// Creates, renames, trashes, and moves files and folders on the real filesystem for the tree's
/// context-menu operations. Every operation is fail-closed: it validates the name, refuses to
/// overwrite an existing destination, and refuses a missing source, throwing `FileMutationError`
/// rather than clobbering. Callers surface the error; nothing is swallowed.
///
/// Refusing to overwrite is not cosmetic — `FileManager.createFile(atPath:)` truncates an existing
/// file, so the existence check below is the only thing standing between "create a.txt" and silently
/// erasing an a.txt that is already there.
public struct FileSystemMutator: Sendable {
  private let trasher: any ItemTrasher

  public init(trasher: any ItemTrasher = SystemTrasher()) {
    self.trasher = trasher
  }

  private var fileManager: FileManager { .default }

  /// Creates an empty file named `name` inside `directory`. Refuses an invalid name or an existing
  /// destination. Returns the new file's URL.
  public func createFile(named name: String, in directory: URL) throws -> URL {
    let url = try validatedDestination(name, in: directory)
    fileManager.createFile(atPath: url.path, contents: Data())
    return url
  }

  /// Creates a folder named `name` inside `directory`. Refuses an invalid name or an existing
  /// destination. Returns the new folder's URL.
  public func createFolder(named name: String, in directory: URL) throws -> URL {
    let url = try validatedDestination(name, in: directory)
    try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  /// Renames `url` to `newName`, keeping it in the same parent directory. Refuses an invalid name, a
  /// missing source, or a name already taken by a sibling. Returns the new URL.
  public func rename(_ url: URL, to newName: String) throws -> URL {
    guard isEntry(url) else { throw FileMutationError.sourceNotFound(url) }
    let destination = try validatedDestination(newName, in: url.deletingLastPathComponent())
    try fileManager.moveItem(at: url, to: destination)
    return destination
  }

  /// Moves `url` to the Trash. Refuses a missing source. When the Trash cannot take the item it
  /// throws `cannotTrash` and leaves the item where it is: it never falls back to an erase.
  public func trash(_ url: URL) throws {
    guard isEntry(url) else { throw FileMutationError.sourceNotFound(url) }
    do {
      try trasher.trash(url)
    } catch {
      throw FileMutationError.cannotTrash(url, reason: error.localizedDescription)
    }
  }

  /// Erases `url` for good (no Trash, no undo), with no check on which item it is. Refuses a missing
  /// source. The Delete Permanently step uses `deletePermanently(_:ifUnchangedSince:)` instead.
  public func deletePermanently(_ url: URL) throws {
    guard isEntry(url) else { throw FileMutationError.sourceNotFound(url) }
    try fileManager.removeItem(at: url)
  }

  /// Erases `url` for good, only if the item there is still the one chosen. A nil `identity` (the item
  /// could not be read when it was chosen) or a different item throws `changedSinceChosen` and erases
  /// nothing. The identity is read again right before the erase.
  public func deletePermanently(_ url: URL, ifUnchangedSince identity: ItemIdentity?) throws {
    guard isEntry(url) else { throw FileMutationError.sourceNotFound(url) }
    guard let identity, ItemIdentity(of: url) == identity else {
      throw FileMutationError.changedSinceChosen(url)
    }
    try fileManager.removeItem(at: url)
  }

  /// Moves `url` into `destinationDirectory`, keeping its name. Refuses a missing source, a
  /// destination that is not a directory, or a name already present there. Returns the new URL.
  public func move(_ url: URL, into destinationDirectory: URL) throws -> URL {
    guard isEntry(url) else { throw FileMutationError.sourceNotFound(url) }
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: destinationDirectory.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw FileMutationError.destinationNotADirectory(destinationDirectory)
    }
    let destination = destinationDirectory.appendingPathComponent(url.lastPathComponent)
    guard !isEntry(destination) else {
      throw FileMutationError.destinationExists(destination)
    }
    try fileManager.moveItem(at: url, to: destination)
    return destination
  }

  /// Validates `name` and returns the intended destination URL inside `directory`, refusing when the
  /// name is unusable or the destination already exists.
  private func validatedDestination(_ name: String, in directory: URL) throws -> URL {
    guard isValidName(name) else { throw FileMutationError.invalidName(name) }
    let url = directory.appendingPathComponent(name)
    guard !isEntry(url) else {
      throw FileMutationError.destinationExists(url)
    }
    return url
  }

  /// Whether something is at `url` — a link counts as itself, never as what it points to (QA pass 5
  /// B1). `fileExists` follows links: a dangling link read as a free name, so a new file there was
  /// written wherever the link points, and the link itself could not be renamed, moved or deleted.
  private func isEntry(_ url: URL) -> Bool {
    (try? fileManager.attributesOfItem(atPath: url.path)) != nil
  }

  private func isValidName(_ name: String) -> Bool {
    !name.isEmpty && !name.contains("/") && name != "." && name != ".."
  }
}
