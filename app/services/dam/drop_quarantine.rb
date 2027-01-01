module Dam
  # Network drops that can't be imported: documents that are folders (see
  # WatchedFolderFiles.package?), files of an unsupported type and damaged ones. A scan moves
  # them, as they are, to a folder in their uploader's own drop area, where the uploader finds
  # them in Finder or Explorer and can take them back. Nothing in it is ever deleted unless
  # someone asks for that.
  #
  # The folder on disk is the only record, so lists and counts stay right when people move
  # things out of it over the network.
  class DropQuarantine
    DIRECTORY = "⚠️ Not imported".freeze

    Item = Struct.new(:folder, :user_id, :path, keyword_init: true) do
      def name = File.basename(path)
      def package? = File.directory?(path)

      # Names an item in the API without giving its path, or taking one.
      def id = OpenSSL::Digest::SHA256.hexdigest([ folder.id, user_id, name ].join("/"))[0, 32]

      # Everything in it, for a document that is a folder.
      def files = package? ? Find.find(path).filter_map { |entry| File.lstat(entry).then { |stat| stat if stat.file? } } : [ File.lstat(path) ]

      def as_json(*)
        stats = files
        { id: id, name: name, kind: package? ? "folder" : "file", size: stats.sum(&:size),
          dropped_at: stats.map(&:mtime).max || File.lstat(path).mtime, watched_folder: { id: folder.id, name: folder.name } }
      end

      def delete! = FileUtils.remove_entry(path)
    end

    def self.directory?(path, user_dir) = File.dirname(path) == user_dir && File.basename(path).b == DIRECTORY.b

    # What a user has in quarantine, in every watched folder of the tenant.
    def self.items_of(user, tenant:)
      Dam::WatchedFolder.where(tenant: tenant).order(:name).flat_map { |folder| new(folder).items(user_id: user.id) }
    end

    def initialize(folder)
      @folder = folder
    end

    # Everyone's items, or one user's.
    def items(user_id: nil)
      user_ids(user_id).flat_map do |id|
        names(directory(id)).map { |name| Item.new(folder: folder, user_id: id, path: File.join(directory(id), name)) }
      end
    end

    def count = user_ids.sum { |id| names(directory(id)).size }

    # Moves a file or folder of a drop area into its uploader's quarantine; returns its new path.
    def take(path)
      user_id = path.delete_prefix("#{folder.drop_dir}/")[%r{\A\d+(?=/)}] or raise ArgumentError, "Not a network drop: #{path}"
      FileUtils.mkdir_p(directory(user_id))
      target = free_path(directory(user_id), File.basename(path))
      File.rename(path, target)
      target
    end

    # Removes a quarantine with nothing in it but system clutter.
    def tidy
      user_ids.each do |id|
        dir = directory(id)
        next if !File.directory?(dir) || names(dir).any?

        Dir.children(dir).each { |name| File.delete(File.join(dir, name)) }
        Dir.rmdir(dir)
      rescue SystemCallError => e
        Rails.logger.warn "Couldn't remove the empty folder #{dir}: #{e.message}"
      end
    end

    private

    attr_reader :folder

    def directory(user_id) = File.join(folder.drop_dir, user_id.to_s, DIRECTORY)

    def user_ids(only = nil)
      return [] unless folder.drop_dir && File.directory?(folder.drop_dir)
      return [ only ] if only

      Dir.children(folder.drop_dir).grep(/\A\d+\z/).map(&:to_i).sort
    end

    def names(dir)
      Dir.children(dir).reject { |name| Dam::WatchedFolderFiles.ignored?(name) }.sort
    rescue SystemCallError
      []
    end

    # "Talk.key", then "Talk 2.key"...
    def free_path(dir, name)
      extension = File.extname(name)
      base = File.basename(name, extension)
      candidates = Enumerator.produce(1, &:next).lazy.map { |n| File.join(dir, n == 1 ? name : "#{base} #{n}#{extension}") }
      candidates.find { |candidate| !File.exist?(candidate) && !File.symlink?(candidate) }
    end
  end
end
