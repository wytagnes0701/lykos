import Cocoa
import CoreServices

struct Stamp: Equatable, Codable {
  let inode: UInt64, device: Int32, seconds: Int, nanos: Int
  let directory: Bool
  init(ticket: CleanTicket) {
    inode = ticket.inode
    device = ticket.device
    seconds = ticket.seconds
    nanos = ticket.nanos
    directory = ticket.path == CleanTicket.installer
  }
  init?(_ url: URL) {
    var s = stat()
    guard lstat(url.path, &s) == 0, [S_IFDIR, S_IFREG].contains(s.st_mode & S_IFMT) else {
      return nil
    }
    inode = s.st_ino
    device = s.st_dev
    seconds = s.st_mtimespec.tv_sec
    nanos = s.st_mtimespec.tv_nsec
    directory = s.st_mode & S_IFMT == S_IFDIR
  }
}
