require "find"

module Dam
  # Which files a watched folder scan picks up, and housekeeping for network drop folders.
  #
  # A scan reads the folder itself (top level only) and, when the folder has a drop
  # directory, every user's drop area under it (recursively: clients create subfolders).
  # Files are left for a later scan while they may still be arriving, and the clutter
  # that operating systems write next to real files is never imported.
  class WatchedFolderFiles
    # A file to import, and for network drops the id of the user who uploaded it.
    Entry = Struct.new(:path, :dropped_by_id) do
      def drop? = !dropped_by_id.nil?
    end

    # Hidden temporary name a client can upload to before renaming the finished file.
    UPLOAD_PREFIX = ".dcubby-upload-".freeze
    # Ignored files, empty files (a WebDAV LOCK on a new name creates one) and empty
    # subfolders are removed from drop areas once they are this old.
    DROP_LEFTOVER_AGE = 1.hour

    # Documents that macOS can save as a folder it shows as one file.
    PACKAGE_EXTENSIONS = %w[.pages .numbers .key .pxd .pxm].freeze
    # A folder is copied in file by file, with pauses, so it has to be quiet for longer.
    PACKAGE_SETTLE_SECONDS = 60

    # Whether a folder with this name is such a document. Its files mean nothing on their own.
    def self.package?(name) = PACKAGE_EXTENSIONS.include?(File.extname(name).downcase)

    def self.ignored?(name)
      name.start_with?(".", "~$") || name.casecmp?("Thumbs.db") || name.casecmp?("desktop.ini")
    end

    def initialize(folder, now: Time.current, settle_seconds: Dam.config.watched_file_settle_seconds)
      @folder = folder
      @now = now
      @settle_seconds = settle_seconds.to_i
    end

    # Files to import: the folder's own files no larger than its max_file_size_bytes, then
    # the drop areas' files (any size: the import refuses and removes oversized drops) and
    # documents that are folders, as one entry each, for the import to put in quarantine.
    def entries
      own_files + drop_files
    end

    # Removes leftovers from the drop areas: ignored and empty files and empty subfolders
    # older than DROP_LEFTOVER_AGE. Each user's own directory is kept, and so is everything in
    # quarantine and in documents that are folders. Errors are logged and skipped; the next scan
    # tries again.
    def clean_drop_dirs
      each_user_dir do |user_dir, _user_id|
        # Ages are read before anything is removed (removing a file makes its folder look
        # new), then the deepest paths go first, so that a folder emptied here goes too.
        found = []
        Find.find(user_dir) do |path|
          next if path == user_dir

          Find.prune if Dam::DropQuarantine.directory?(path, user_dir)
          stat = File.lstat(path)
          Find.prune if package_dir?(path, stat) && package_stats(path).any?
          found << [ path, stat ] if stat.mtime <= @now - DROP_LEFTOVER_AGE
        rescue SystemCallError
          next
        end
        found.sort_by { |path, _| -path.count("/") }.each { |path, stat| remove_leftover(path, stat, user_dir) }
      end
    end

    private

    attr_reader :folder

    def own_files
      Dir.children(folder.path).sort.filter_map do |name|
        next if self.class.ignored?(name)

        path = File.join(folder.path, name)
        stat = file_stat(path)
        next unless stat && settled?(stat)
        next if stat.size > folder.max_file_size_bytes

        Entry.new(path, nil)
      end
    end

    def drop_files
      entries = []
      each_user_dir do |user_dir, user_id|
        Find.find(user_dir) do |path|
          name = File.basename(path)
          if path != user_dir && self.class.ignored?(name)
            Find.prune
            next
          end
          Find.prune if Dam::DropQuarantine.directory?(path, user_dir)
          if path != user_dir && package_dir?(path)
            entries << Entry.new(path, user_id) if package_settled?(path)
            Find.prune
          end
          stat = file_stat(path)
          next unless stat && stat.size.positive? && settled?(stat)

          entries << Entry.new(path, user_id)
        end
      end
      entries.sort_by(&:path)
    end

    # Each <drop_dir>/<user id> directory, with the user id.
    def each_user_dir
      dir = folder.drop_dir
      return unless dir && File.directory?(dir)

      Dir.children(dir).sort.each do |name|
        next unless name.match?(/\A\d+\z/)

        user_dir = File.join(dir, name)
        yield user_dir, name.to_i if File.directory?(user_dir) && !File.symlink?(user_dir)
      end
    end

    # A regular file's stat, or nil (folders, symlinks, files that vanished).
    def file_stat(path)
      stat = File.lstat(path)
      stat if stat.file?
    rescue SystemCallError
      nil
    end

    def package_dir?(path, stat = File.lstat(path)) = stat.directory? && self.class.package?(File.basename(path))

    # The stats of the files in a folder, except empty ones and clutter.
    def package_stats(path)
      Find.find(path).filter_map { |entry| file_stat(entry) unless self.class.ignored?(File.basename(entry)) }.select { |stat| stat.size.positive? }
    end

    # Has files, and nothing in it has changed for a while.
    def package_settled?(path)
      quiet_since = @now - [ @settle_seconds, @settle_seconds.zero? ? 0 : PACKAGE_SETTLE_SECONDS ].max
      package_stats(path).any? && Find.find(path).all? { |entry| File.lstat(entry).mtime <= quiet_since }
    end

    # Whether the file or any folder it is in (below user_dir) has an ignored name, so the
    # scan never imports it.
    def ignored_path?(path, user_dir)
      path.delete_prefix("#{user_dir}/").split("/").any? { |part| self.class.ignored?(part) }
    end

    # Unchanged for settle_seconds: a file being copied in keeps getting newer.
    def settled?(stat)
      stat.mtime <= @now - @settle_seconds
    end

    def remove_leftover(path, stat, user_dir)
      if stat.directory?
        Dir.rmdir(path) if Dir.empty?(path)
      elsif stat.size.zero? || stat.symlink? || ignored_path?(path, user_dir)
        File.delete(path)
      end
    rescue SystemCallError => e
      Rails.logger.warn "WATCHED_FOLDER_SCAN_JOB: Couldn't remove #{path}: #{e.message}"
    end
  end
end
