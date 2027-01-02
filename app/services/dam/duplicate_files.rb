module Dam
  # Duplicates that are already in the library, from before Dam::Deduplication or restored from
  # the recycle bin: groups of assets with the same checksum and size, and merging each group
  # into one asset. Image edits aren't counted: making one is a choice.
  #
  # The asset that is kept is the one with a version history, or else the oldest. A group is
  # left alone when several have a history, or when one that would go is checked out.
  module DuplicateFiles
    # code: versions, checked_out, file_missing or not_found.
    class Refused < StandardError
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    # key names the group in the API. ids: the asset to keep, then the others. blocked: why it
    # can't be merged (versions or checked_out), or nil.
    Group = Struct.new(:key, :byte_size, :count, :ids, :blocked, keyword_init: true) do
      def extra_bytes = byte_size * (count - 1)
    end
    Merged = Struct.new(:asset, :copies, :bytes, keyword_init: true)

    # The one to keep comes first.
    KEEP_FIRST = "(dam_assets.current_version > 1) DESC, dam_assets.id".freeze
    # How far two boxes around the same face may be apart, as a share of the picture.
    SAME_FACE = 0.02

    module_function

    # A page of groups, those that waste the most space first.
    def page(tenant, page: 1, per_page: 20)
      rows(groups(tenant).order(Arel.sql("dam_assets.file_byte_size * (COUNT(*) - 1) DESC, dam_assets.file_byte_size, dam_assets.file_checksum"))
                         .limit(per_page).offset((page - 1) * per_page))
    end

    # How many groups and extra copies there are and the space the copies take, in all and of
    # those that can be merged.
    def totals(tenant)
      sql = <<~SQL.squish
        SELECT COUNT(*) AS groups, COALESCE(SUM(copies - 1), 0) AS copies, COALESCE(SUM((copies - 1) * byte_size), 0) AS bytes,
               COUNT(*) FILTER (WHERE blocked IS NULL) AS mergeable_groups,
               COALESCE(SUM(copies - 1) FILTER (WHERE blocked IS NULL), 0) AS mergeable_copies,
               COALESCE(SUM((copies - 1) * byte_size) FILTER (WHERE blocked IS NULL), 0) AS mergeable_bytes
        FROM (#{groups(tenant).to_sql}) found
      SQL
      Dam::Asset.connection.select_one(sql).transform_values(&:to_i).symbolize_keys
    end

    # The next groups that can be merged, in an order that doesn't change as others go.
    def mergeable(tenant, after: nil, limit: 20)
      found = groups(tenant).having("(#{BLOCKED}) IS NULL").order(:file_byte_size, :file_checksum).limit(limit)
      if after.present?
        size, checksum = parse(after)
        found = found.where("(dam_assets.file_byte_size, dam_assets.file_checksum) > (?, ?)", size, checksum)
      end
      rows(found)
    end

    # Keeps one asset of the group and gives it what the others have: tags, collections, drop
    # zones, faces, people's pictures, image edits, and a description if it has none. The others
    # go to the recycle bin. "asset_merging.dam" lets the host move its own references.
    def merge(tenant, key)
      size, checksum = parse(key)
      merged = Dam::Deduplication.one_at_a_time(tenant.id, checksum, size) do
        Dam::Asset.transaction do
          assets = originals(tenant).where(file_byte_size: size, file_checksum: checksum).order(Arel.sql(KEEP_FIRST)).lock.to_a
          kept = choose(assets)
          copies = assets - [ kept ]
          copies.each { |copy| absorb(kept, copy) }
          kept.touch
          Merged.new(asset: kept, copies: copies, bytes: size * copies.size)
        end
      end
      merged.copies.each { |copy| Dam::PurgeAssetJob.set(wait_until: copy.purge_after).perform_later(copy.id) }
      merged
    end

    def key_for(byte_size, checksum) = "#{byte_size}:#{checksum}"

    def parse(key)
      size, checksum = key.to_s.split(":", 2)
      size = Integer(size, 10, exception: false) if size
      raise Refused.new(:not_found, "These files aren't duplicates any more.") if size.nil? || checksum.blank?

      [ size, checksum ]
    end

    def originals(tenant)
      Dam::Asset.not_deleted.where(tenant_id: tenant.id, parent_asset_id: nil).where.not(file_checksum: nil).where.not(file_byte_size: nil)
    end

    BLOCKED = <<~SQL.squish.freeze
      CASE WHEN COUNT(*) FILTER (WHERE dam_assets.current_version > 1) > 1 THEN 'versions'
           WHEN COUNT(dam_assets.checked_out_by_id) > (CASE WHEN (array_agg(dam_assets.checked_out_by_id ORDER BY #{KEEP_FIRST}))[1] IS NULL THEN 0 ELSE 1 END)
           THEN 'checked_out' END
    SQL

    def groups(tenant)
      originals(tenant).group(:file_byte_size, :file_checksum).having("COUNT(*) > 1")
                       .select("dam_assets.file_byte_size AS byte_size, dam_assets.file_checksum AS checksum, COUNT(*) AS copies, " \
                               "array_agg(dam_assets.id ORDER BY #{KEEP_FIRST}) AS asset_ids, #{BLOCKED} AS blocked")
    end

    def rows(found)
      found.map do |row|
        Group.new(key: key_for(row.byte_size, row.checksum), byte_size: row.byte_size, count: row.copies, ids: row.asset_ids, blocked: row.blocked)
      end
    end

    # The asset to keep, now that all are locked. Its file must be in storage: a copy whose file
    # was lost is the one to let go.
    def choose(assets)
      raise Refused.new(:not_found, "These files aren't duplicates any more.") if assets.size < 2

      with_history = assets.select { |asset| asset.current_version > 1 }
      raise Refused.new(:versions, "More than one of these documents has earlier versions.") if with_history.size > 1

      kept = (with_history.presence || assets).find { |asset| Dam::Deduplication.stored?(asset) }
      raise Refused.new(:file_missing, "The file to keep is missing from storage.") unless kept
      raise Refused.new(:checked_out, "One of these documents is checked out.") if (assets - [ kept ]).any?(&:checked_out?)

      kept
    end

    # Tags and collections are copied, so a copy that is restored still has its own; the rest can
    # only belong to one asset and moves.
    def absorb(kept, copy)
      Dam.instrument("asset_merging", asset: copy, into: kept)
      (copy.tag_ids - kept.asset_tags.reload.map(&:tag_id)).each { |tag_id| kept.asset_tags.create!(tag_id: tag_id, tenant_id: kept.tenant_id) }
      collections = copy.collection_assets.pluck(:collection_id).uniq - kept.collection_assets.reload.map(&:collection_id)
      collections.each { |id| kept.collection_assets.create!(collection_id: id, tenant_id: kept.tenant_id) }
      copy.drop_zone_files.where.not(drop_zone_id: kept.drop_zone_files.select(:drop_zone_id)).to_a.uniq(&:drop_zone_id)
          .each { |file| file.update!(asset: kept) }
      merge_faces(kept, copy)
      Dam::FacePerson.where(thumbnail_asset_id: copy.id).update_all(thumbnail_asset_id: kept.id, updated_at: Time.current)
      Dam::WatchedFolderDuplicate.where(asset_id: copy.id).update_all(asset_id: kept.id)
      move_notices(kept, copy)
      move_edits(kept, copy)
      kept.update!(description: copy.description) if kept.description.blank? && copy.description.present?
      copy.soft_delete!
    end

    # The same file has the same faces. If the kept asset has them too, only the names it lacks
    # are taken over.
    def merge_faces(kept, copy)
      faces = copy.face_detections.to_a
      mine = kept.face_detections.reload.to_a
      return faces.each { |face| face.update!(asset: kept) } if mine.empty?

      mine.select { |face| face.person_id.nil? }.each do |face|
        same = faces.find { |other| other.person_id && same_place?(face, other) }
        face.update!(person: same.person) if same
      end
    end

    def same_place?(one, other)
      %i[bounding_box_x bounding_box_y bounding_box_width bounding_box_height].all? { |side| (one.public_send(side) - other.public_send(side)).abs <= SAME_FACE }
    end

    # "Already in library" notices open the asset that is still there.
    def move_notices(kept, copy)
      notices = Dam::DuplicateDrop.where(asset_id: copy.id)
      notices.find_each do |notice|
        Dam::DuplicateDrop.exists?(user_id: notice.user_id, asset_id: kept.id, name: notice.name) ? notice.destroy! : notice.update!(asset: kept)
      end
    end

    # Edits of the copy, edits of those and so on, in the recycle bin too. Saved one by one, so
    # each change is announced.
    def move_edits(kept, copy)
      direct = copy.derived_assets.to_a
      seen = [ copy.id ]
      level = direct
      while level.any?
        level.each { |edit| edit.update_attribute(:lineage_id, kept.lineage_identifier) }
        seen.concat(level.map(&:id))
        level = Dam::Asset.where(parent_asset_id: level.map(&:id)).where.not(id: seen).to_a
      end
      direct.each { |edit| edit.update_attribute(:parent_asset_id, kept.id) }
    end
    private_class_method :originals, :groups, :rows, :choose, :absorb, :merge_faces, :same_place?, :move_notices, :move_edits
  end
end
