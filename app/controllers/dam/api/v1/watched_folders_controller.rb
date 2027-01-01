class Dam::Api::V1::WatchedFoldersController < Dam::Api::V1::BaseController
  # Watched folders read paths on the server, so only tenant owners and admins manage them.
  before_action :require_watched_folder_manager!
  before_action :set_watched_folder, only: [ :show, :update, :destroy, :scan_now, :scan_history, :notifications ]

  # GET /api/watched_folders
  def index
    @watched_folders = tenant_scope(Dam::WatchedFolder).order(:name)
    render json: @watched_folders.map { |folder| folder_json(folder) }
  end

  # GET /api/watched_folders/:id
  def show
    render json: folder_json(@watched_folder)
  end

  # POST /api/watched_folders
  def create
    @watched_folder = Dam::WatchedFolder.new(watched_folder_params.merge(tenant: Dam.current_tenant))

    if @watched_folder.save
      render json: folder_json(@watched_folder), status: :created
    else
      render json: { errors: @watched_folder.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /api/watched_folders/:id
  def update
    if @watched_folder.update(watched_folder_params)
      render json: folder_json(@watched_folder)
    else
      render json: { errors: @watched_folder.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # DELETE /api/watched_folders/:id
  def destroy
    @watched_folder.destroy
    head :no_content
  end

  # POST /api/watched_folders/:id/scan_now
  def scan_now
    Rails.logger.info "🔍 SCAN_NOW: Received scan request for folder ID: #{@watched_folder.id}, name: '#{@watched_folder.name}'"
    Rails.logger.info "🔍 SCAN_NOW: Folder can_scan?: #{@watched_folder.can_scan?}"
    Rails.logger.info "🔍 SCAN_NOW: Folder active?: #{@watched_folder.active?}"
    Rails.logger.info "🔍 SCAN_NOW: Folder path exists?: #{File.directory?(@watched_folder.path)}"
    Rails.logger.info "🔍 SCAN_NOW: Folder path readable?: #{File.readable?(@watched_folder.path)}"

    begin
      Rails.logger.info "🚀 SCAN_NOW: Scheduling WatchedFolderScanJob for folder ID: #{@watched_folder.id}"
      Dam::WatchedFolderScanJob.perform_later(@watched_folder.id)
      Rails.logger.info "✅ SCAN_NOW: Job scheduled successfully for folder ID: #{@watched_folder.id}"
      render json: { message: "Scan for '#{@watched_folder.name}' has been scheduled." }, status: :ok
    rescue => e
      Rails.logger.error "❌ SCAN_NOW: Failed to schedule scan for folder ID: #{@watched_folder.id}, error: #{e.message}"
      Rails.logger.error "❌ SCAN_NOW: Error backtrace: #{e.backtrace.join('\n')}"
      render json: { error: "Failed to schedule scan: #{e.message}" }, status: :unprocessable_entity
    end
  end

  # GET /api/watched_folders/:id/scan_history
  def scan_history
    @scans = @watched_folder.folder_scans.order(started_at: :desc).limit(50)
    scans = @scans.map do |scan|
      scan.as_json(only: [ :id, :watched_folder_id, :started_at, :completed_at, :files_found, :files_processed, :files_skipped, :errors_count, :error_details, :status, :created_at, :updated_at ]).merge(
        duration: scan.duration,
        success_rate: scan.success_rate,
        error_rate: scan.error_rate
      )
    end
    render json: scans
  end

  # GET /api/watched_folders/:id/notifications
  def notifications
    @notifications = @watched_folder.watch_folder_notifications.order(created_at: :desc).limit(50)
    render json: {
      notifications: @notifications.map do |notification|
        notification.as_json(only: [ :id, :watched_folder_id, :type, :title, :message, :file_path, :status, :metadata, :created_at, :updated_at ]).merge(
          time_ago: notification.time_ago
        )
      end,
      unread_count: @watched_folder.watch_folder_notifications.where(status: "unread").count
    }
  end

  private

  FOLDER_FIELDS = %i[id name path scan_frequency_value scan_frequency_unit active max_file_size_bytes auto_tags
                     last_scanned_at next_scan_at total_files_found total_files_processed total_errors
                     network_drops drop_access drop_group_ids dav_slug created_at updated_at].freeze

  def folder_json(folder)
    folder.as_json(only: FOLDER_FIELDS).merge(
      can_scan: folder.can_scan?,
      scan_frequency_display: folder.scan_frequency_display,
      max_file_size_display: folder.max_file_size_display,
      auto_tag_names: folder.auto_tag_names,
      unread_notifications_count: folder.unread_notifications_count,
      dav_url: folder.dav_url,
      quarantined_count: Dam::DropQuarantine.new(folder).count
    )
  end

  def require_watched_folder_manager!
    return if current_user.admin? || current_user.tenant_owner?

    render_error("Forbidden", :forbidden)
  end

  def set_watched_folder
    @watched_folder = tenant_scope(Dam::WatchedFolder).find(params[:id])
  end

  def watched_folder_params
    params.require(:watched_folder).permit(
      :name, :path, :scan_frequency_value, :scan_frequency_unit,
      :active, :max_file_size_bytes, :auto_tags, :network_drops, :drop_access, drop_group_ids: []
    )
  end
end
