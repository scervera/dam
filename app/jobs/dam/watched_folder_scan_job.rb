module Dam
  class WatchedFolderScanJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    def perform(watched_folder_id)
      Rails.logger.info "🚀 WATCHED_FOLDER_SCAN_JOB: Starting scan for folder ID: #{watched_folder_id}"
      folder = Dam::WatchedFolder.find(watched_folder_id)
      Rails.logger.info "📁 WATCHED_FOLDER_SCAN_JOB: Found folder: '#{folder.name}' at path: '#{folder.path}'"

      # Set tenant context for the job execution (required for tenant-scoped callbacks)
      Dam.current_tenant = folder.tenant
    Rails.logger.info "🏢 WATCHED_FOLDER_SCAN_JOB: Set tenant context: #{folder.tenant.name} (ID: #{folder.tenant.id})"

    # Create scan with explicit tenant assignment
    # Use build to avoid association callbacks that might not set tenant
    scan = folder.folder_scans.build(
      started_at: Time.current,
      tenant: folder.tenant
    )
    scan.save!
    Rails.logger.info "📊 WATCHED_FOLDER_SCAN_JOB: Created scan record with ID: #{scan.id}"

    begin
      # Check if folder is accessible
      unless folder.can_scan?
        raise "Folder is not accessible: #{folder.path}"
      end

      # Files in the folder itself (not subfolders), then its network drops. Files that may
      # still be arriving, and system clutter (.DS_Store, ._*, Thumbs.db...), are left out.
      folder_files = Dam::WatchedFolderFiles.new(folder)
      entries = folder_files.entries

      scan.update!(files_found: entries.count)

      entries.each_slice(100) do |batch|
        process_file_batch(batch, folder, scan)
      end
      folder_files.clean_drop_dirs
      Dam::DropQuarantine.new(folder).tidy

      # Mark scan as completed
      scan.mark_completed!
      Rails.logger.info "✅ WATCHED_FOLDER_SCAN_JOB: Scan completed successfully for folder ID: #{watched_folder_id}"

      # Update folder statistics
      folder.update!(
        last_scanned_at: scan.started_at,
        next_scan_at: folder.next_scan_time,
        total_files_found: folder.total_files_found + scan.files_found,
        total_files_processed: folder.total_files_processed + scan.files_processed,
        total_errors: folder.total_errors + scan.errors_count
      )
      Rails.logger.info "📊 WATCHED_FOLDER_SCAN_JOB: Updated folder statistics - files found: #{scan.files_found}, processed: #{scan.files_processed}, errors: #{scan.errors_count}"

      # Only notify when something happened; a quiet folder is scanned every few minutes.
      if scan.files_processed.positive? || scan.errors_count.positive?
        Dam::WatchFolderNotification.create_scan_completed(
          folder,
          scan.files_processed,
          scan.errors_count
        )
      end

    rescue => e
      Rails.logger.error "WatchedFolderScanJob failed for folder #{folder.id}: #{e.message}"
      Rails.logger.error e.backtrace.first(20).join("\n")

      # Notify when the folder starts failing, not on every retry while it stays broken
      # (an unplugged drive or offline share would otherwise notify every interval).
      previous_scan = folder.folder_scans.where.not(id: scan.id).order(:started_at, :id).last
      scan.mark_failed!(e.message)
      Dam::WatchFolderNotification.create_scan_failed(folder, e.message) unless previous_scan&.failed?

      # Update folder error count
      folder.increment!(:total_errors)
    ensure
      # Clear tenant context after job completes
      Dam.current_tenant = nil
    end
  end

  private

  def process_file_batch(entries, folder, scan)
    entries.each do |entry|
      file_path = entry.path
      begin
        dropped_by = drop_user(folder, entry.dropped_by_id) if entry.drop?
        case import_file(file_path, folder, scan, drop: entry.drop?, dropped_by: dropped_by)
        when :checked_in
          scan.increment_files_processed! # Has its own notification.
        when :imported
          scan.increment_files_processed!
          Dam::WatchFolderNotification.create_file_imported(folder, file_path, dropped_by: dropped_by)
        else
          scan.increment_files_skipped!
        end

      rescue => e
        Rails.logger.error "Failed to import file #{file_path}: #{e.message}"
        # Its contents won't get better: a damaged drop isn't tried again at every scan.
        if entry.drop? && e.is_a?(ActiveRecord::RecordInvalid) && e.record.is_a?(Dam::Asset)
          quarantine(file_path, folder, reason: e.record.errors.full_messages.to_sentence, dropped_by: dropped_by)
          scan.increment_files_skipped!
          next
        end

        scan.add_error(file_path, e.message)

          # Create failure notification
          Dam::WatchFolderNotification.create_file_import_failed(folder, file_path, e.message)
      end
    end
  end

  # The user a network drop is credited to: whoever uploaded it, or the import user when
  # that account is gone or disabled.
  def drop_user(folder, user_id)
    @drop_users ||= {}
    return @drop_users[user_id] if @drop_users.key?(user_id)

    user = begin
      Dam.config.find_tenant_user.call(folder.tenant, user_id)
    rescue ActiveRecord::RecordNotFound
      nil
    end
    @drop_users[user_id] = user unless user.nil? || user.try(:disabled?)
  end

  # Imports one file. Returns :imported, :checked_in for a network drop that became a new
  # version of the document its uploader has checked out, or :skipped for files that are too large, of an
  # unsupported type, already imported, or already in the library under any name. Network drops (drop: true) are always removed
  # once imported, and when too large; those of an unsupported type, and documents that are
  # folders, go to quarantine. dropped_by owns the asset.
  def import_file(file_path, folder, scan, drop: false, dropped_by: nil)
    keep_originals = drop ? false : Dam.config.watched_folder_keep_originals
    file_name = File.basename(file_path)

    if drop && File.directory?(file_path)
      quarantine(file_path, folder, reason: "it's saved as a folder. Save it as a single file, then drop it again.", dropped_by: dropped_by)
      return :skipped
    end

    file_size = File.size(file_path)
    if drop && file_size > folder.max_file_size_bytes
      Dam::WatchFolderNotification.create_size_limit_exceeded(folder, file_path, file_size)
      remove_oversized_file(file_path, folder)
      return :skipped
    end

    max_file_size = Dam::Asset.max_file_size_limit
    if file_size > max_file_size
      Rails.logger.warn "WATCHED_FOLDER_SCAN_JOB: Skipping #{file_name}: #{(file_size / 1.megabyte.to_f).round(1)} MB is over the #{(max_file_size / 1.gigabyte.to_f).round(2)} GB limit"
      remove_oversized_file(file_path, folder) unless keep_originals
      return :skipped
    end

    # Detect the type from the file's contents (and name), without running a shell command:
    # file names come from whoever can write to the watched folder.
    # A private key called server.key isn't a Keynote document: it's skipped like other types.
    mime_type, impostor = File.open(file_path, "rb") do |io|
      type = Marcel::MimeType.for(io, name: file_name)
      [ type, Dam::FileContents.impostor?(io, type) ]
    end
    if impostor || !Dam::Asset.new.accepted_types.include?(mime_type)
      Rails.logger.info "WATCHED_FOLDER_SCAN_JOB: Skipping #{file_name}: unsupported type #{mime_type}"
      # A drop area is private staging: an unsupported file would be tried at every scan.
      if drop
        quarantine(file_path, folder, reason: impostor ? Dam::FileContents::MESSAGE : "#{mime_type} files can't be imported", dropped_by: dropped_by)
      end
      return :skipped
    end

    # Already imported from this path. In keep-originals mode the file stays, so this is
    # how repeated scans recognize it; otherwise finish the interrupted move.
    existing_asset = Dam::Asset.unscoped.find_by(tenant: folder.tenant, original_path: file_path)
    if existing_asset
      delete_original_file(file_path, existing_asset) unless keep_originals
      return :skipped
    end

    return :skipped if keep_originals && Dam::WatchedFolderDuplicate.remembered?(folder, file_path)

    # The user auto-imported files are attributed to: the uploader of a network drop,
    # otherwise the host's import user.
    tenant_user = dropped_by || Dam.config.import_user_for.call(folder.tenant)

    unless tenant_user
      Rails.logger.error "❌ WATCHED_FOLDER_SCAN_JOB: No active user found for tenant #{folder.tenant.name}. Cannot create asset."
      raise "No active user found for tenant #{folder.tenant.name}"
    end

    if dropped_by && check_in(file_path, mime_type, folder, dropped_by)
      return :checked_in
    end

      # Create asset record with explicit tenant assignment
      asset = Dam::Asset.new(
      name: File.basename(file_path),
      original_path: file_path,
      auto_imported: true,
      watched_folder: folder,
      import_scan: scan,
      tenant: folder.tenant, # Explicitly set tenant from folder
      user: tenant_user
    )

    # Attach file using Active Storage
    # Open file and attach, ensuring it's properly saved
    added = nil
    File.open(file_path, "rb") do |file_io|
      asset.file.attach(
        io: file_io,
        filename: File.basename(file_path),
        content_type: mime_type
      )

      # Save the asset (this also saves the attachment), unless the library has the file
      added = Dam::Deduplication.add(asset) or raise ActiveRecord::RecordInvalid, asset
      next if added.duplicate?

      # Verify the file was actually written to storage
      unless asset.file.attached? && asset.file.service.exist?(asset.file.key)
        raise "Failed to save file to storage: #{File.basename(file_path)}"
      end

      Rails.logger.info "✅ WATCHED_FOLDER_SCAN_JOB: File attached and verified - #{File.basename(file_path)} (key: #{asset.file.key})"
    end

    # Apply auto-tags from the watched folder
    apply_auto_tags(added.asset, folder)

    if added.duplicate?
      Rails.logger.info "WATCHED_FOLDER_SCAN_JOB: #{file_name} is already in the library (asset #{added.asset.id})"
      if keep_originals
        Dam::WatchedFolderDuplicate.remember!(folder, file_path, added.asset)
      else
        File.delete(file_path)
        Dam::WatchFolderNotification.create_duplicate_removed(folder, file_path, asset: added.asset, dropped_by: dropped_by)
        Dam::DuplicateDrop.remember!(user: dropped_by, asset: added.asset, name: file_name) if dropped_by
      end
      return :skipped
    end

    # Move semantics: remove the original once it's safely stored.
    delete_original_file(file_path, asset) unless keep_originals

    # Generate thumbnail in background if needed. A PDF's is already queued, at a low priority
    # (Dam::PdfPreviewJob).
    if asset.requires_thumbnail? && !asset.pdf?
      Dam::AssetThumbnailJob.perform_later(asset.id)
    end

    :imported
  rescue => e
    Rails.logger.error "Error importing file #{file_path}: #{e.message}"
    raise e
  end

  # Checks the file in when dropped_by has the document with its name checked out. Returns whether
  # it did; a file that can't be checked in is imported like any other.
  def check_in(file_path, mime_type, folder, dropped_by)
    file_name = File.basename(file_path)
    document = Dam::DocumentVersions.checked_out_document(tenant: folder.tenant, user: dropped_by, filename: file_name)
    return false unless document

    blob = File.open(file_path, "rb") do |io|
      return false if Dam::FileContents.mismatch?(io, mime_type)

      ActiveStorage::Blob.create_and_upload!(io: io, filename: file_name, content_type: mime_type, identify: false)
    end
    begin
      result = Dam::DocumentVersions.check_in(document, blob, user: dropped_by, filename: file_name)
    ensure
      blob.purge unless result && !result.unchanged?
    end

    File.delete(file_path)
    Dam::WatchFolderNotification.create_document_checked_in(folder, file_path, asset: document, result: result, dropped_by: dropped_by)
    true
  rescue Dam::DocumentVersions::Refused => e
    Rails.logger.info "WATCHED_FOLDER_SCAN_JOB: #{file_name} isn't a new version of asset #{document.id}: #{e.message}"
    false
  end

  def remove_oversized_file(file_path, folder)
    File.delete(file_path)
    Rails.logger.info "WATCHED_FOLDER_SCAN_JOB: Deleted oversized file #{File.basename(file_path)} from the watched folder"
  rescue SystemCallError => e
    Rails.logger.warn "WATCHED_FOLDER_SCAN_JOB: Couldn't delete oversized file #{file_path}: #{e.message}"
  end

  # Left where it is when it can't be moved; the next scan tries again.
  def quarantine(file_path, folder, reason:, dropped_by:)
    moved_to = Dam::DropQuarantine.new(folder).take(file_path)
    Rails.logger.info "WATCHED_FOLDER_SCAN_JOB: Put #{File.basename(file_path)} in quarantine: #{reason}"
    Dam::WatchFolderNotification.create_drop_quarantined(folder, moved_to, reason: reason, dropped_by: dropped_by)
  rescue SystemCallError => e
    Rails.logger.warn "WATCHED_FOLDER_SCAN_JOB: Couldn't move #{file_path} to quarantine: #{e.message}"
  end

  def apply_auto_tags(asset, folder)
    return unless folder.has_auto_tags?

    Rails.logger.info "🏷️ WATCHED_FOLDER_SCAN_JOB: Applying auto-tags to asset #{asset.id}: #{folder.auto_tag_names.join(', ')}"

    folder.auto_tag_names.each do |tag_name|
      begin
        asset.add_tag(tag_name)
        Rails.logger.info "🏷️ WATCHED_FOLDER_SCAN_JOB: Added auto-tag '#{tag_name}' to asset #{asset.id}"
      rescue => e
        Rails.logger.error "🏷️ WATCHED_FOLDER_SCAN_JOB: Failed to add auto-tag '#{tag_name}' to asset #{asset.id}: #{e.message}"
      end
    end
  end

  def delete_original_file(file_path, asset)
    begin
      # Verify the file exists before attempting deletion
      if File.exist?(file_path)
        # Double-check that the asset was successfully saved and has a file attached
        if asset.persisted? && asset.file.attached?
          # Delete the original file from the watcher folder
          File.delete(file_path)

          Rails.logger.info "Successfully moved file #{file_path} to S3 storage and deleted original"

          # Update the asset to reflect that the original file was moved
          asset.update!(original_path: nil) # Clear the original path since file no longer exists locally

            # Create success notification for file move
            Dam::WatchFolderNotification.create_file_moved(asset.watched_folder, file_path)
        else
          Rails.logger.warn "Asset not properly saved or file not attached, skipping deletion of #{file_path}"
        end
      else
        Rails.logger.warn "Original file #{file_path} no longer exists, may have been deleted already"
      end
    rescue => e
      # Log the error but don't fail the entire import process
      Rails.logger.error "Failed to delete original file #{file_path}: #{e.message}"

        # Create a notification about the deletion failure
        Dam::WatchFolderNotification.create_file_deletion_failed(asset.watched_folder, file_path, e.message)
      end
    end
  end
end
