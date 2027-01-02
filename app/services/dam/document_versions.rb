module Dam
  # Check-out, check-in and the version history of documents and design files. An asset holds
  # its latest file; older ones are in Dam::AssetVersion. Every change takes the asset's row
  # lock and looks at the rules again, so two people can't check in at once.
  #
  # Who may do what is Dam::AssetPolicy's; what may be done is decided here, by raising Refused.
  module DocumentVersions
    # code is for clients: not_versionable, filename_mismatch, checked_out, newer_version,
    # current_version, invalid_file or deleted. extra goes into the answer with it.
    class Refused < StandardError
      attr_reader :code, :extra

      def initialize(code, message, **extra)
        @code = code
        @extra = extra
        super(message)
      end
    end

    Result = Data.define(:number, :unchanged) do
      def unchanged? = unchanged
    end

    module_function

    # Shows everyone that user is working on the latest version, and keeps others from adding
    # one. Doing it twice changes nothing.
    def check_out(asset, user)
      asset.with_lock do
        refuse_unversionable(asset)
        refuse_checked_out(asset, user)
        next if asset.checked_out_by?(user)

        asset.update!(checked_out_by: user, checked_out_at: Time.current, checked_out_version: asset.current_version)
      end
    end

    def release(asset)
      asset.with_lock { asset.update!(NOT_CHECKED_OUT) if asset.checked_out? }
    end

    NOT_CHECKED_OUT = { checked_out_by_id: nil, checked_out_at: nil, checked_out_version: nil }.freeze

    # Raises Refused unless user may check in a file with this name. base_version is the version
    # they started from, when known: for whoever has the document checked out, it's the one they
    # took, unless they say otherwise.
    def check!(asset, user, filename:, base_version: nil)
      raise Refused.new(:deleted, "The document was deleted.") if asset.deleted_at

      refuse_unversionable(asset)
      refuse_checked_out(asset, user)
      unless asset.filename_matches?(filename)
        raise Refused.new(:filename_mismatch, "The filename must match the original, \"#{asset.download_filename}\". " \
                                              "To add a file with another name, upload it as a new file.",
                          expected_filename: asset.download_filename)
      end

      base_version ||= asset.checked_out_version if asset.checked_out_by?(user)
      return if base_version.nil? || base_version >= asset.current_version

      raise Refused.new(:newer_version, "Version #{asset.current_version} was added after you started from version #{base_version}.",
                        current_version: asset.current_version)
    end

    # Adds a stored file as the next version and releases the checkout. A file that is the same
    # as the latest version only releases it. The caller purges a blob that wasn't used: after
    # Refused, or when the result is unchanged?.
    def check_in(asset, blob, user:, filename:, note: nil, base_version: nil)
      asset.with_lock do
        check!(asset, user, filename: filename, base_version: base_version)
        next unchanged(asset) if same_file?(asset, blob.checksum, blob.byte_size)

        add(asset, blob, user: user, note: note, filename: filename)
      end
    end

    # As check_in, for a sender that has only worked out the file's checksum. Returns nil when
    # the file is a different one and has to be sent.
    def check_in_unchanged(asset, user:, filename:, checksum:, byte_size:, base_version: nil)
      asset.with_lock do
        check!(asset, user, filename: filename, base_version: base_version)
        unchanged(asset) if same_file?(asset, checksum, byte_size)
      end
    end

    # Makes an older version the latest again, as a new version with the same stored file. A
    # checkout of user's own stays.
    def restore(asset, number, user:)
      asset.with_lock do
        refuse_unversionable(asset)
        refuse_checked_out(asset, user)
        refuse_current(asset, number, "Version #{number} is already the latest.")
        version = asset.versions.find_by!(number: number)
        checkout = asset.slice(:checked_out_by_id, :checked_out_at, :checked_out_version).symbolize_keys
        pictures = { thumbnail: version.thumbnail.blob, preview: version.preview.blob }.compact

        add(asset, version.file.blob, user: user, filename: version.filename, restored_from: version.number, **checkout, **pictures)
      end
    end

    # Deletes an older version for good.
    def delete(asset, number)
      asset.with_lock do
        refuse_current(asset, number, "The latest version can't be deleted. Delete the document instead.")
        asset.versions.find_by!(number: number).destroy!
      end
    end

    # Newest first. A document without rows gets its version 1, unsaved.
    def history(asset)
      rows = asset.versions.includes(:user, file_attachment: :blob, thumbnail_attachment: :blob, preview_attachment: :blob)
                  .order(number: :desc).to_a
      rows.presence || [ first_version(asset) ]
    end

    # The version with this number, or nil.
    def find(asset, number)
      number.to_i == asset.current_version && asset.versions.none? ? first_version(asset) : asset.versions.find_by(number: number)
    end

    # The document user has checked out that a dropped file belongs to: the one with its name,
    # if there is only one.
    def checked_out_document(tenant:, user:, filename:)
      found = Dam::Asset.not_deleted.where(tenant: tenant, checked_out_by_id: user.id).select { |asset| asset.filename_matches?(filename) }
      found.first if found.one?
    end

    # The documents in assets (a relation) with each of these filenames: { filename => [assets] },
    # oldest first, without the filenames that have none. For asking, before an upload, whether
    # a file is a new version.
    def with_filenames(assets, filenames)
      wanted = filenames.uniq.group_by { |filename| Dam::Asset.filename_key(filename) }
      types = Dam::Asset::DOCUMENT_CONTENT_TYPES + Dam::DesignFile::IMAGE_TYPES
      # Names only, to load just the documents that may match.
      names = assets.joins(file_attachment: :blob).where(active_storage_blobs: { content_type: types })
                    .pluck("dam_assets.id", "dam_assets.name", "active_storage_blobs.filename")
      ids = names.filter_map do |id, name, stored|
        id if [ stored, name, "#{name}#{File.extname(stored)}" ].any? { |mine| wanted.key?(Dam::Asset.filename_key(mine)) }
      end
      documents = assets.where(id: ids).includes(:checked_out_by, :user, :tenant, :tags, file_attachment: :blob, thumbnail_attachment: :blob).order(:id).to_a
      wanted.values.flatten.index_with { |filename| documents.select { |asset| asset.filename_matches?(filename) } }.compact_blank
    end

    def same_file?(asset, checksum, byte_size)
      checksum.present? && asset.file_checksum == checksum && asset.file_byte_size == byte_size
    end

    def unchanged(asset)
      asset.update!(NOT_CHECKED_OUT) if asset.checked_out?
      Result.new(number: asset.current_version, unchanged: true)
    end

    # The asset's files become the previous version's, and blob its own. Attaching a new file
    # before moving the old one would delete it.
    def add(asset, blob, user:, filename:, note: nil, restored_from: nil, **attributes)
      first_version(asset).save! if asset.versions.none?
      blob.update!(filename: asset.file.filename) # The document keeps its filename, whatever its case here.
      previous = asset.versions.find_by!(number: asset.current_version)
      ActiveStorage::Attachment.where(record_type: Dam::Asset.polymorphic_name, record_id: asset.id, name: %w[file thumbnail preview])
                               .update_all(record_type: Dam::AssetVersion.polymorphic_name, record_id: previous.id)
      asset.reload

      number = asset.current_version + 1
      asset.assign_attributes(NOT_CHECKED_OUT.merge(attributes))
      asset.assign_attributes(file: blob, current_version: number, exif_data: nil, image_width: nil, image_height: nil)
      raise Refused.new(:invalid_file, asset.errors.full_messages.to_sentence) unless asset.valid?
      raise Refused.new(:invalid_file, "The file isn't a document.") unless asset.versionable?

      asset.save!
      asset.versions.create!(tenant_id: asset.tenant_id, number: number, user: user, note: note.presence, restored_from: restored_from,
                             filename: filename, content_type: blob.content_type, byte_size: blob.byte_size, checksum: blob.checksum)
      Result.new(number: number, unchanged: false)
    end

    # What's known of a document's only version.
    def first_version(asset)
      Dam::AssetVersion.new(asset: asset, tenant_id: asset.tenant_id, number: asset.current_version, user_id: asset.user_id,
                            created_at: asset.created_at, filename: asset.filename, content_type: asset.content_type,
                            byte_size: asset.file.blob&.byte_size, checksum: asset.file.blob&.checksum)
    end

    def refuse_unversionable(asset)
      raise Refused.new(:not_versionable, "Only documents and design files have versions.") unless asset.versionable?
    end

    def refuse_checked_out(asset, user)
      return if !asset.checked_out? || asset.checked_out_by?(user)

      raise Refused.new(:checked_out, "Someone else has this document checked out.", **asset.checkout_json)
    end

    def refuse_current(asset, number, message)
      raise Refused.new(:current_version, message) if number.to_i == asset.current_version
    end

    private_class_method :unchanged, :add, :first_version, :refuse_unversionable, :refuse_checked_out, :refuse_current
  end
end
