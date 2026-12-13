module Dam
  class Group < ApplicationRecord
    belongs_to :owner, class_name: Dam.user_class_name
    belongs_to :tenant, class_name: Dam.tenant_class_name
    has_many :group_memberships, class_name: "Dam::GroupMembership", dependent: :destroy
    has_many :members, through: :group_memberships, source: :user, class_name: Dam.user_class_name
    # Deleting a group makes the smart folders shared with it private to their creators
    # (unshare_smart_folders), in the same transaction.
    has_many :smart_folders, class_name: "Dam::SmartFolder"

    before_validation { self.name = name.strip if name }
    before_destroy :unshare_smart_folders

    # Names are unique per tenant regardless of case, so the smart folder group picker never
    # shows two identical names.
    validates :name, presence: true, length: { maximum: 255 }
    validates :name, uniqueness: { scope: :tenant_id, case_sensitive: false }
    validates :tenant_id, presence: true

    # How many smart folders destroy made private (set by destroy).
    attr_reader :unshared_smart_folders_count

    # Renames groups whose names clash within a tenant, ignoring case: the oldest keeps its name and
    # the others become "Design (2)", "Design (3)", ... Returns the number of groups renamed.
    def self.rename_duplicate_names!
      renamed = 0
      clashes = group(:tenant_id, Arel.sql("LOWER(name)")).having("COUNT(*) > 1").pluck(:tenant_id, Arel.sql("LOWER(name)"))
      clashes.each do |tenant_id, key|
        taken = where(tenant_id: tenant_id).pluck(:name).map(&:downcase).to_set
        where(tenant_id: tenant_id).where("LOWER(name) = ?", key).order(:id).drop(1).each do |group|
          n = 2
          n += 1 while taken.include?("#{group.name} (#{n})".downcase)
          new_name = "#{group.name} (#{n})"
          group.update_columns(name: new_name, updated_at: Time.current)
          taken << new_name.downcase
          renamed += 1
        end
      end
      renamed
    end
    scope :for_user, ->(user) {
      joins(:group_memberships).where(group_memberships: { user_id: user.id })
    }

    def add_member(user, role: "member")
      group_memberships.find_or_create_by(user: user, tenant: tenant) do |membership|
        membership.role = role
      end
    end

    def remove_member(user)
      group_memberships.where(user: user).destroy_all
    end

    def member?(user)
      members.include?(user)
    end

    def admin?(user)
      group_memberships.where(user: user, role: "admin").exists?
    end

    private

    # Smart folders shared with this group become personal, keeping shared_user_ids, rather than
    # staying shared with a group that no longer exists.
    def unshare_smart_folders
      @unshared_smart_folders_count = smart_folders.update_all(visibility_level: "personal", group_id: nil, updated_at: Time.current)
    end
  end
end
