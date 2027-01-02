module Dam
  class WatchedFolder < ApplicationRecord
    # Associations
    belongs_to :tenant, class_name: Dam.tenant_class_name
    has_many :folder_scans, class_name: "Dam::FolderScan", dependent: :destroy
    has_many :assets, class_name: "Dam::Asset", foreign_key: "watched_folder_id", dependent: :nullify
    has_many :watched_folder_duplicates, class_name: "Dam::WatchedFolderDuplicate", dependent: :delete_all
    has_many :watch_folder_notifications, class_name: "Dam::WatchFolderNotification", dependent: :destroy

    # Validations
    validates :name, presence: true, length: { maximum: 255 }
    validates :path, presence: true, uniqueness: { scope: :tenant_id }
    validates :tenant_id, presence: true
    validate :path_within_allowed_roots
    validates :scan_frequency_value, presence: true,
              numericality: { greater_than: 0, less_than_or_equal_to: 999 }
    validates :scan_frequency_unit, inclusion: { in: %w[minutes hours days] }
    validates :max_file_size_bytes, presence: true,
              numericality: { greater_than: 0, less_than_or_equal_to: 100.gigabytes }

    validates :drop_access, inclusion: { in: %w[writers groups] }
    validates :dav_slug, presence: true, format: { with: /\A[a-z0-9][a-z0-9-]*\z/ },
                         uniqueness: { scope: :tenant_id }, length: { maximum: 64 }
    validate :dav_slug_unchanged, on: :update
    validate :drop_groups_valid, if: -> { will_save_change_to_drop_group_ids? || will_save_change_to_drop_access? || will_save_change_to_network_drops? }
    validate :network_drops_available, if: -> { network_drops? && will_save_change_to_network_drops? }

    # Constants
    SCAN_FREQUENCY_UNITS = %w[minutes hours days].freeze

    # Scopes
    scope :active, -> { where(active: true) }
    scope :due_for_scan, -> { where("next_scan_at <= ?", Time.current) }

    # Callbacks
    before_validation :normalize_path
    before_validation :normalize_drop_group_ids
    before_validation :assign_dav_slug, if: -> { dav_slug.blank? }
    after_create :schedule_next_scan
    after_update :reschedule_if_frequency_changed

    # Instance methods

    # Time between scans, from scan_frequency_value and scan_frequency_unit.
    def scan_interval
      scan_frequency_value.public_send(scan_frequency_unit)
    end

    # When the next scan is due after the last successful one (now if there was none).
    def next_scan_time
      return Time.current if last_scanned_at.nil?

      last_scanned_at + scan_interval
    end

    # Called when a scan is started: the next one is due a full interval from now, whether
    # this scan succeeds or fails, so a folder that can't be read isn't retried every pass.
    def schedule_after_scan_start!
      update!(next_scan_at: Time.current + scan_interval)
    end

    def scan_frequency_display
      "#{scan_frequency_value} #{scan_frequency_unit}"
    end

    def max_file_size_display
      "#{(max_file_size_bytes / 1.gigabyte.to_f).round(1)} GB"
    end

    def last_scan
      folder_scans.order(:started_at).last
    end

    def unread_notifications_count
      watch_folder_notifications.unread.count
    end

    def recent_notifications(limit = 10)
      watch_folder_notifications.order(created_at: :desc).limit(limit)
    end

    # Auto-tagging methods
    def auto_tag_names
      return [] if auto_tags.blank?
      auto_tags.split(",").map(&:strip).reject(&:blank?)
    end

    def auto_tag_names=(tag_names)
      self.auto_tags = tag_names.is_a?(Array) ? tag_names.join(", ") : tag_names
    end

    def has_auto_tags?
      auto_tag_names.any?
    end

    def can_scan?
      active? && File.directory?(path) && File.readable?(path)
    end

    def scan_now!
      return false unless can_scan?

      Dam::WatchedFolderScanJob.perform_later(id)
      schedule_after_scan_start!
      true
    end

    # Network drops

    # Gives every folder without one a slug (folders created before network drops). Run once
    # after adding the columns.
    def self.assign_missing_dav_slugs!
      where(dav_slug: nil).find_each { |folder| folder.update_columns(dav_slug: folder.send(:unique_dav_slug)) }
    end

    # Whether user may upload into this folder over the network: drops on, folder active,
    # the user can upload, and (with drop_access "groups") is in one of drop_group_ids.
    # Viewers never can.
    def drop_allowed?(user)
      return false unless network_drops? && active? && Dam.config.drop_root.present?
      return false if user.nil? || user.try(:disabled?) || user.tenant != tenant
      return false unless user.dam_writer?(tenant)
      return true if drop_access == "writers"

      Dam::GroupMembership.where(user_id: user.id, group_id: drop_group_ids).exists?
    end

    # Where this folder's network uploads go: one directory per user under it.
    def drop_dir
      File.join(Dam.config.drop_root.to_s, id.to_s) if Dam.config.drop_root.present?
    end

    def drop_dir_for(user)
      File.join(drop_dir, user.id.to_s) if drop_dir
    end

    def dav_url
      Dam.config.dav_url_for.call(self) if network_drops?
    end

    private

    def unique_dav_slug
      base = name.to_s.parameterize.first(56).delete_suffix("-").presence || "folder"
      taken = self.class.where(tenant_id: tenant_id).where.not(id: id).where("dav_slug = ? OR dav_slug LIKE ?", base, "#{base}-%")
                  .pluck(:dav_slug).to_set
      candidate = base
      n = 1
      candidate = "#{base}-#{n += 1}" while taken.include?(candidate)
      candidate
    end

    # The slug is part of the address people save in Finder or a mapped drive, so it is
    # made once, from the name, and kept when the folder is renamed.
    def assign_dav_slug
      self.dav_slug = unique_dav_slug
    end

    def dav_slug_unchanged
      errors.add(:dav_slug, "can't be changed") if dav_slug_changed? && dav_slug_was.present?
    end

    def normalize_drop_group_ids
      self.drop_group_ids = Array(drop_group_ids).map { |gid| Integer(gid, exception: false) }.compact.uniq
    end

    # Checked only when the drop settings change: a group deleted later leaves its id here
    # (drop_allowed? ignores it), and that mustn't make the scanner's own saves fail.
    def drop_groups_valid
      ids = Array(drop_group_ids)
      if drop_access == "groups" && network_drops? && ids.empty?
        errors.add(:drop_group_ids, "must include at least one group")
      end
      return if ids.empty?

      found = Dam::Group.where(tenant_id: tenant_id, id: ids).count
      errors.add(:drop_group_ids, "must be groups in this organization") if found != ids.size
    end

    def network_drops_available
      if Dam.config.drop_root.blank?
        errors.add(:base, "Network drops aren't set up on this server.")
      elsif (reason = Dam.config.network_drops_unavailable_reason.call(tenant)).present?
        errors.add(:base, reason)
      end
    end

    def normalize_path
      self.path = File.expand_path(path) if path.present?
    end

    def schedule_next_scan
      update_column(:next_scan_at, next_scan_time)
    end

    def reschedule_if_frequency_changed
      if saved_change_to_scan_frequency_value? || saved_change_to_scan_frequency_unit?
        schedule_next_scan
      end
    end

    # With Dam.config.watched_folder_roots set, the path (after resolving ".." and symlinks)
    # must be one of the roots or inside one.
    def path_within_allowed_roots
      roots = Array(Dam.config.watched_folder_roots).map { |root| resolved_path(root.to_s) }
      return if roots.empty? || path.blank?

      expanded = resolved_path(path)
      return if roots.any? { |root| expanded == root || expanded.start_with?("#{root.chomp('/')}/") }

      errors.add(:path, "must be inside #{roots.join(' or ')}")
    end

    def resolved_path(value)
      File.realpath(value)
    rescue SystemCallError
      File.expand_path(value)
    end
  end
end
