module Dam
  class Tag < ApplicationRecord
    belongs_to :tenant, class_name: Dam.tenant_class_name
    has_many :asset_tags, class_name: "Dam::AssetTag", dependent: :destroy
    has_many :assets, through: :asset_tags, class_name: "Dam::Asset"

    # Callbacks
    before_validation :ensure_tenant_is_set
    after_commit :bump_asset_list_cache_version, on: [ :create, :update, :destroy ]

    # Renaming a tag changes every asset that has it (deleting one does so through asset_tags).
    after_update :touch_assets, if: :saved_change_to_name?

    # Validations
    # Names are unique per tenant regardless of case: "Beach" and "beach" are one tag.
    validates :name, presence: true, uniqueness: { scope: :tenant_id, case_sensitive: false }, length: { minimum: 2, maximum: 50 }
    validates :name, format: { with: /\A[a-zA-Z0-9\s\-_:]+\z/, message: "can only contain letters, numbers, spaces, hyphens, underscores, and colons" }
    validates :tenant_id, presence: true

    # Scopes
    scope :popular, -> { joins(:asset_tags).group("dam_tags.id").order("COUNT(dam_asset_tags.id) DESC") }
    scope :recent, -> { order(created_at: :desc) }
    scope :alphabetical, -> { order(:name) }
    # Tags with any of these names, ignoring case and surrounding spaces.
    scope :named, ->(names) { where("LOWER(#{table_name}.name) IN (?)", Array(names).map { |n| lookup_key(n) }) }

    # The lookup form of a name: stripped and lowercased.
    def self.lookup_key(name)
      name.to_s.strip.downcase
    end

    # The tenant's tag with this name in any case, or nil.
    def self.find_named(name, tenant:)
      where(tenant: tenant).named(name).order(:id).first
    end

    # The tenant's tag with this name in any case; else a new tag spelled as given (stripped).
    # Like find_or_create_by, returns an unsaved tag when the name is invalid.
    def self.find_or_create_named(name, tenant:)
      name = name.to_s.strip
      find_named(name, tenant: tenant) || create(name: name, tenant: tenant)
    rescue ActiveRecord::RecordNotUnique
      find_named(name, tenant: tenant) || raise
    end

    # Merges tags that differ only by case into one per name, keeping the one on the most assets
    # (then the oldest). Their assets move to it and are touched, and smart folders that named the
    # others name it instead. Returns the number of tags removed.
    def self.merge_case_duplicates!
      removed = 0
      dupes = group(:tenant_id, Arel.sql("LOWER(name)")).having("COUNT(*) > 1").pluck(:tenant_id, Arel.sql("LOWER(name)"))
      dupes.each do |tenant_id, key|
        transaction do
          tags = where(tenant_id: tenant_id).named(key).to_a
          survivor = tags.max_by { |t| [ t.asset_tags.count, -t.id ] }
          (tags - [ survivor ]).each do |tag|
            survivor.absorb!(tag)
            removed += 1
          end
        end
      end
      removed
    end

    # Moves another tag's assets to this tag and removes it.
    def absorb!(other)
      have = asset_tags.pluck(:asset_id).to_set
      other.asset_tags.find_each do |asset_tag|
        if have.include?(asset_tag.asset_id)
          asset_tag.destroy!
        else
          asset_tag.update!(tag: self)
          have << asset_tag.asset_id
        end
      end
      Dam::SmartFolder.where(tenant_id: tenant_id).find_each do |folder|
        next unless folder.tag_names.any? { |n| self.class.lookup_key(n) == self.class.lookup_key(other.name) }

        names = folder.tag_names.map { |n| self.class.lookup_key(n) == self.class.lookup_key(name) ? name : n }
        folder.update_columns(tag_criteria: names.uniq { |n| self.class.lookup_key(n) }.join(", "), updated_at: Time.current)
      end
      other.asset_tags.reset
      other.destroy!
    end

    # Methods
    def asset_count
      assets.not_deleted.count
    end

    def normalized_name
      self.class.lookup_key(name)
    end

    def similar_tags
      Dam::Tag.where(tenant: tenant).where("name ILIKE ?", "%#{name}%").where.not(id: id).limit(5)
    end

    def to_param
      name.parameterize
    end

    private

    def touch_assets
      assets.find_each(&:touch)
    end

    def bump_asset_list_cache_version
      return if tenant_id.blank?

      key = "dam:assets:list:v1:tenant:#{tenant_id}:ver"
      Rails.cache.increment(key, 1, initial: 1)
    rescue => e
      Rails.logger.warn "Failed to bump asset list cache version for tenant #{tenant_id}: #{e.message}"
    end

    def ensure_tenant_is_set
      if tenant_id.blank? && Dam.current_tenant.present?
        self.tenant = Dam.current_tenant
        self.tenant_id = Dam.current_tenant.id
      end
    end
  end
end
