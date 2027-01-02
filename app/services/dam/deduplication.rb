module Dam
  # Keeps one copy of each file. Every way a file enters the library (uploads, drop zones,
  # watched folders, network drops, a host's own imports) adds its asset with .add, which
  # gives back the asset that already has the file instead of storing it again.
  #
  # Two files are the same when their checksum (the base64 MD5 Active Storage keeps) and size
  # are, whatever their names. A document's older versions count too. Image edits and new
  # versions (Dam::DocumentVersions) are saved directly: making one is a choice.
  module Deduplication
    # version: for a duplicate, the number of the asset's version that has the file.
    Result = Struct.new(:asset, :duplicate, :restored, :version, keyword_init: true) do
      def duplicate? = duplicate
      def restored? = restored
    end

    module_function

    # Saves asset, or finds the one in its tenant that has the same file and gives it asset's
    # tags, taking it out of the recycle bin if it's there. Returns a Result with the asset
    # that is in the library, or nil when asset is invalid (see its errors). The block gets
    # that asset in the same transaction, for what belongs with it (a drop zone file).
    #
    # After a duplicate, asset is unsaved; a blob that was stored beforehand is the caller's
    # to purge.
    def add(asset)
      return unless asset.valid?

      blob = asset.file.blob
      one_at_a_time(asset.tenant_id, blob.checksum, blob.byte_size) do
        Dam::Asset.transaction do
          existing = match(tenant_id: asset.tenant_id, checksum: blob.checksum, byte_size: blob.byte_size)
          restored = existing ? absorb(existing, tag_names: asset.pending_tag_names) : false
          asset.save! unless existing
          yield(existing || asset) if block_given?
          version = version_with(existing, checksum: blob.checksum, byte_size: blob.byte_size) if existing
          Result.new(asset: existing || asset, duplicate: existing.present?, restored: restored, version: version)
        end
      end
    end

    # The oldest asset with this file, or else one with it as an older version: in the library,
    # or else (with_deleted) in the recycle bin and not about to be purged. A file that is
    # missing from storage doesn't count, so sending it again works.
    def match(tenant_id:, checksum:, byte_size:, with_deleted: true)
      return if checksum.blank?

      file = { tenant_id: tenant_id, checksum: checksum, byte_size: byte_size }
      find_in(Dam::Asset.not_deleted, **file) ||
        (with_deleted && find_in(Dam::Asset.deleted.where("purge_after IS NULL OR purge_after > ?", Time.current), **file)) ||
        nil
    end

    def find_in(assets, tenant_id:, checksum:, byte_size:)
      assets.where(tenant_id: tenant_id, file_checksum: checksum, file_byte_size: byte_size).order(:id).find { |asset| stored?(asset) } ||
        Dam::AssetVersion.where(tenant_id: tenant_id, checksum: checksum, byte_size: byte_size, asset_id: assets.select(:id))
                         .order(:id).find { |version| stored?(version) }&.asset
    end

    # The number of asset's version with this file: the latest, or else the newest that has it.
    def version_with(asset, checksum:, byte_size:)
      return asset.current_version if Dam::DocumentVersions.same_file?(asset, checksum, byte_size)

      asset.versions.where(checksum: checksum, byte_size: byte_size).maximum(:number)
    end

    # Whether the library has a file of this size: if not, a new one can't be a duplicate, and
    # its checksum needn't be worked out.
    def size_known?(tenant_id:, byte_size:)
      Dam::Asset.not_deleted.where(tenant_id: tenant_id, file_byte_size: byte_size).where.not(file_checksum: nil).exists? ||
        Dam::AssetVersion.where(tenant_id: tenant_id, byte_size: byte_size).where.not(checksum: nil).exists?
    end

    # Gives an asset what a second copy of its file came with. Returns whether that took it out
    # of the recycle bin.
    def absorb(existing, tag_names: [])
      restored = existing.deleted_at.present?
      existing.restore_from_recycle_bin! if restored
      Array(tag_names).each { |name| existing.add_tag(name) }
      restored
    end

    # record: an asset or a version. The latest version's file is with the asset.
    def stored?(record)
      blob = record.file.blob
      blob.present? && blob.service.exist?(blob.key)
    end

    # Two copies of a file arriving together are added one after the other. Active Storage
    # stores a file after its transaction commits, so the lock is held until then; inside a
    # caller's transaction it can only be held until that ends.
    def one_at_a_time(tenant_id, checksum, byte_size)
      connection = Dam::Asset.connection
      key = connection.quote("dam_same_file:#{tenant_id}:#{checksum}:#{byte_size}")
      if connection.transaction_open?
        connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{key}, 0))")
        return yield
      end

      connection.execute("SELECT pg_advisory_lock(hashtextextended(#{key}, 0))")
      begin
        yield
      ensure
        connection.execute("SELECT pg_advisory_unlock(hashtextextended(#{key}, 0))")
      end
    end
    private_class_method :one_at_a_time, :find_in
  end
end
