module Dam
  class WatchFolderNotification < ApplicationRecord
    # Disable single-table inheritance since we use 'type' for notification types
    self.inheritance_column = nil

    # Constants
    NOTIFICATION_TYPES = %w[
      file_imported
      file_moved
      scan_completed
      scan_failed
      file_import_failed
      file_deletion_failed
      folder_inaccessible
      size_limit_exceeded
      file_dropped
      drop_refused
      drop_quarantined
      duplicate_removed
      document_checked_in
    ].freeze

    # Associations
    belongs_to :watched_folder, class_name: "Dam::WatchedFolder"
    belongs_to :tenant, class_name: Dam.tenant_class_name

    # Validations
    validates :type, presence: true, inclusion: { in: NOTIFICATION_TYPES }
    validates :title, presence: true, length: { maximum: 255 }
    validates :message, presence: true
    validates :status, inclusion: { in: %w[unread read dismissed] }
    validates :tenant_id, presence: true

    # Scopes
    scope :unread, -> { where(status: "unread") }
    scope :read, -> { where(status: "read") }
    scope :dismissed, -> { where(status: "dismissed") }
    scope :recent, -> { order(created_at: :desc) }

    # Class methods
    # dropped_by: the user who uploaded the file over the network, if it was a network drop.
    def self.create_file_imported(folder, file_path, dropped_by: nil)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "file_imported",
        title: "File Imported",
        message: "Successfully imported #{File.basename(file_path)}",
        file_path: file_path,
        status: "unread",
        metadata: dropped_by ? { dropped_by: Dam.config.serialize_user.call(dropped_by) } : nil
      )
    end

    # A file uploaded into the folder over the network (recorded by the host when the upload
    # arrives; the scan imports it later).
    def self.create_file_dropped(folder, user:, file_name:, size:, ip:)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "file_dropped",
        title: "File Dropped",
        message: "#{file_name} was dropped over the network",
        file_path: file_name,
        status: "unread",
        metadata: { dropped_by: Dam.config.serialize_user.call(user), size: size, ip: ip }
      )
    end

    # A network sign-in or upload into the folder that was refused. email is what the client
    # sent, which may not be an account.
    def self.create_drop_refused(folder, reason:, ip:, email: nil)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "drop_refused",
        title: "Network Drop Refused",
        message: "Refused #{email.presence || 'a connection'} from #{ip}: #{reason}",
        status: "unread",
        metadata: { reason: reason, ip: ip, email: email.presence }.compact
      )
    end

    # A network drop that couldn't be imported and was moved to its uploader's "Not imported"
    # folder (Dam::DropQuarantine).
    def self.create_drop_quarantined(folder, file_path, reason:, dropped_by: nil)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "drop_quarantined",
        title: "Drop Not Imported",
        message: "#{File.basename(file_path)} is in the \"Not imported\" folder: #{reason}",
        file_path: file_path,
        status: "unread",
        metadata: { reason: reason, dropped_by: dropped_by && Dam.config.serialize_user.call(dropped_by) }.compact
      )
    end

    # A file that was removed from the folder without being imported, because the library has it
    # as asset, perhaps under another name.
    def self.create_duplicate_removed(folder, file_path, asset:, dropped_by: nil)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "duplicate_removed",
        title: "Already in the Library",
        message: "#{File.basename(file_path)} wasn't added again: the library has it as \"#{asset.name}\"",
        file_path: file_path,
        status: "unread",
        metadata: { asset_id: asset.id, asset_name: asset.name,
                    dropped_by: dropped_by && Dam.config.serialize_user.call(dropped_by) }.compact
      )
    end

    # A network drop that became the next version of a document its uploader had checked out, or
    # was the same as its latest version. result: a Dam::DocumentVersions::Result.
    def self.create_document_checked_in(folder, file_path, asset:, result:, dropped_by:)
      message = if result.unchanged?
        "#{File.basename(file_path)} hasn't changed, so \"#{asset.name}\" stays at version #{result.number}"
      else
        "#{File.basename(file_path)} is now version #{result.number} of \"#{asset.name}\""
      end
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "document_checked_in",
        title: "Document Checked In",
        message: message,
        file_path: file_path,
        status: "unread",
        metadata: { asset_id: asset.id, asset_name: asset.name, version: result.number, unchanged: result.unchanged?,
                    dropped_by: Dam.config.serialize_user.call(dropped_by) }
      )
    end

    def self.create_file_moved(folder, file_path)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "file_moved",
        title: "File Moved to S3",
        message: "Successfully moved #{File.basename(file_path)} to S3 storage and deleted original",
        file_path: file_path,
        status: "unread"
      )
    end

    def self.create_scan_completed(folder, files_processed, errors_count)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "scan_completed",
        title: "Scan Completed",
        message: "Processed #{files_processed} files with #{errors_count} errors",
        status: "unread"
      )
    end

    def self.create_scan_failed(folder, error_message)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "scan_failed",
        title: "Scan Failed",
        message: "Scan failed: #{error_message}",
        status: "unread",
        metadata: { error: error_message }
      )
    end

    def self.create_file_import_failed(folder, file_path, error_message)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "file_import_failed",
        title: "File Import Failed",
        message: "Failed to import #{File.basename(file_path)}: #{error_message}",
        file_path: file_path,
        status: "unread",
        metadata: { error: error_message }
      )
    end

    def self.create_file_deletion_failed(folder, file_path, error_message)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "file_deletion_failed",
        title: "File Deletion Failed",
        message: "Failed to delete original file #{File.basename(file_path)} after S3 upload: #{error_message}",
        file_path: file_path,
        status: "unread",
        metadata: { error: error_message }
      )
    end

    def self.create_folder_inaccessible(folder, error_message)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "folder_inaccessible",
        title: "Folder Inaccessible",
        message: "Cannot access folder: #{error_message}",
        status: "unread",
        metadata: { error: error_message }
      )
    end

    def self.create_size_limit_exceeded(folder, file_path, file_size)
      create!(
        watched_folder: folder,
        tenant: folder.tenant,
        type: "size_limit_exceeded",
        title: "File Too Large",
        message: "#{File.basename(file_path)} (#{(file_size / 1.megabyte.to_f).round(1)} MB) exceeds size limit",
        file_path: file_path,
        status: "unread",
        metadata: { file_size: file_size, size_limit: folder.max_file_size_bytes }
      )
    end

    # Instance methods
    def unread?
      status == "unread"
    end

    def read?
      status == "read"
    end

    def dismissed?
      status == "dismissed"
    end

    def mark_as_read!
      update!(status: "read")
    end

    def dismiss!
      update!(status: "dismissed")
    end

    def time_ago
      time_diff = Time.current - created_at

      if time_diff < 1.minute
        "Just now"
      elsif time_diff < 1.hour
        "#{time_diff.to_i / 1.minute} minutes ago"
      elsif time_diff < 1.day
        "#{time_diff.to_i / 1.hour} hours ago"
      else
        "#{time_diff.to_i / 1.day} days ago"
      end
    end
  end
end
