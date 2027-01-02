module Dam
  # A file left in a watched folder that keeps its originals, whose contents the library
  # already had. Remembered so it isn't read again at every scan, until the file changes or the
  # asset is deleted for good (the row goes with it).
  class WatchedFolderDuplicate < ApplicationRecord
    belongs_to :watched_folder, class_name: "Dam::WatchedFolder"
    belongs_to :asset, class_name: "Dam::Asset"

    def self.remember!(folder, path, asset)
      find_or_initialize_by(watched_folder: folder, path: path).update!(asset: asset, **facts(path))
    end

    def self.remembered?(folder, path) = exists?(watched_folder: folder, path: path, **facts(path))

    def self.facts(path)
      stat = File.stat(path)
      { byte_size: stat.size, modified_at: stat.mtime.floor(6) }
    end
  end
end
