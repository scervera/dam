module Dam
  # Settings a host application uses to plug the DAM into its own tenants, users,
  # authentication and storage. Set them in an initializer:
  #
  #   Dam.configure do |config|
  #     config.tenant_class = "Account"
  #     config.parent_controller = "Api::BaseController"
  #     config.current_tenant = -> { Current.account }
  #   end
  #
  # Model classes and the parent controller are read when DAM classes load, so set them
  # in an initializer, before any Dam model or controller is referenced.
  #
  # Side effects the host may care about are published as ActiveSupport::Notifications
  # events instead of settings (see Dam.instrument):
  #   "asset_created.dam"     payload { asset: }  after an asset is created and committed
  #   "asset_updated.dam"     payload { asset: }  after an asset, its tags or its files change,
  #                                               or it is restored from the recycle bin
  #   "asset_deleted.dam"     payload { asset: }  after an asset is moved to the recycle bin,
  #                                               and again when its row is deleted
  #                                               (asset.destroyed?); can repeat
  #   "collection_changed.dam"  payload { collection: }  after a collection or its membership
  #                                               changes, or it is deleted (destroyed?)
  #   "asset_destroying.dam"  payload { asset: }  before an asset row is deleted; remove
  #                                               rows that reference it (errors abort)
  #   "ai_usage.dam"          payload { tenant:, input_tokens:, output_tokens:, provider:,
  #                                     model: } after each AI request
  class Configuration
    DEFAULT_QUEUE_NAMES = {
      default: :default,       # thumbnails, derivatives, watched-folder scans
      ai: :default,            # auto-tagging and face detection
      purge: :default,         # recycle-bin purges
      scheduler: :default      # Dam::WatchedFolderSchedulerJob
    }.freeze

    # Class names (strings) of the host's tenant and user models.
    attr_accessor :tenant_class, :user_class

    # Class name of the controller Dam::Api::V1::BaseController inherits. It must provide
    # authenticate_user! (a before_action), current_user, tenant_scope(relation),
    # render_success(data, status) and render_error(message, status), and should respond
    # to Pundit::NotAuthorizedError (e.g. 403).
    attr_accessor :parent_controller

    # Read and set the current tenant and user (callables). The setters receive the new
    # value (or nil); jobs set the tenant while they work and clear it afterwards.
    attr_accessor :current_tenant, :set_current_tenant, :current_user, :set_current_user

    # ->(token) { user or nil }: authenticates the Authorization: Bearer header on
    # GET /assets/:id/stream, which skips the parent controller's authenticate_user!. Check
    # revocation here. Browsers' <video> and <audio> elements can't send the header; they
    # use the URL from GET /assets/:id/stream_url instead (see stream_url_strategy).
    attr_accessor :authenticate_token

    # ->(user, request) { tenant or nil }: the tenant a header-authenticated stream request
    # acts in. Must only return a tenant the user belongs to; nil responds 404.
    attr_accessor :tenant_for_request

    # What GET /assets/:id/stream_url returns:
    #   :auto     a presigned storage URL, or a signed stream URL when the file is on the
    #             Disk service (which can't presign) or presigning fails
    #   :storage  always a presigned storage URL (S3, R2, GCS, Azure)
    #   :signed   always a signed stream URL: /assets/:id/stream?st=<token>, served by the app
    attr_accessor :stream_url_strategy

    # How long a presigned storage URL stays valid (default 15 minutes). Storage checks it
    # on every Range request, so a player must fetch a new URL to seek after it expires.
    attr_accessor :stream_url_ttl

    # How long a signed stream token (?st=) stays valid (default 2 hours): long enough for
    # a player's Range requests during one viewing.
    attr_accessor :stream_token_ttl

    # Secret that signs stream tokens. nil (default) derives one from the app's
    # secret_key_base; changing it invalidates tokens already handed out.
    attr_accessor :stream_token_secret

    # ->(user_id, tenant) { user or nil }: the user a stream token was issued to, if they
    # may still stream in the tenant. Return nil for disabled or deleted users and users
    # who left the tenant. Default: find_tenant_user, rejecting users whose disabled? is
    # true.
    attr_accessor :stream_token_user

    # Migration aid. false (default): a login token in ?token= is rejected (401). true:
    # GET /assets/:id/stream still accepts it, and logs a deprecation warning each time.
    # Login tokens in URLs leak through proxy logs, browser history and Referer headers;
    # turn this off once clients use GET /assets/:id/stream_url.
    attr_accessor :accept_session_token_in_query

    # Origins allowed to read GET /assets/:id/stream with fetch/XHR (e.g. hls.js) or through
    # a <video>/<audio> element that sets crossOrigin: an array of strings such as
    # [ "https://app.example.com" ], or ->(origin) { true/false }. The request's Origin is
    # echoed back when allowed. Default: none. Elements without crossOrigin don't need CORS.
    # Presigned storage URLs don't come here; the storage bucket needs its own CORS rule.
    attr_accessor :stream_allowed_origins

    # ->(tenant, user_id) { user }: finds a user who belongs to the tenant (adding group
    # members). Raise ActiveRecord::RecordNotFound when there is none.
    attr_accessor :find_tenant_user

    # ->(tenant) { user or nil }: who owns files a watched folder imports for the tenant.
    attr_accessor :import_user_for

    # -> { true/false }: soft-delete assets to a recycle bin instead of destroying them.
    attr_accessor :soft_delete_enabled
    # -> { Integer }: days a soft-deleted asset stays in the recycle bin.
    attr_accessor :asset_retention_days
    # ->(kind) { service name or nil }: Active Storage service for generated files
    # (kind is "derivative"); nil uses the default service.
    attr_accessor :storage_service_for

    # ->(tenant) { Hash or nil }: the tenant's watermark for GET /assets/:id/watermarked, or
    # nil when it has none (the endpoint then answers 404). The Hash:
    #   image:    the watermark file's bytes: PNG (transparency is kept), WebP or JPEG. SVG
    #             works only where libvips's SVG loader is allowed, which Active Storage
    #             turns off (Vips.block_untrusted)
    #   opacity:  0.0..1.0
    #   scale:    watermark width as a fraction of the image width, 0.01..1.0
    #   position: one of Dam::ApplyWatermark::POSITIONS, e.g. "bottom_right"
    #   keep_metadata: optional; true keeps the image's EXIF/XMP/IPTC metadata (GPS location,
    #             camera...), which is removed by default
    # See Dam::ApplyWatermark for how it is sized and placed.
    attr_accessor :watermark_for

    # ->(user) { Hash } and ->(tenant) { Hash }: how an asset's user and tenant appear in
    # asset responses.
    attr_accessor :serialize_user, :serialize_tenant

    # Array of ->(asset) { Hash }: extra attributes for every asset in API responses. A key
    # the DAM already uses replaces its value. List responses are cached and shared between
    # users, so the result must depend on the asset only.
    #   config.asset_serializer_extensions << ->(asset) { { rating: Rating.for(asset) } }
    attr_accessor :asset_serializer_extensions

    # -> { String }: prefix of the per-tenant AWS Rekognition face collections
    # ("<prefix>-tenant-<id>").
    attr_accessor :face_collection_prefix

    # Active Job queue for each kind of DAM job; keys as in DEFAULT_QUEUE_NAMES. Missing
    # keys fall back to the defaults, so a host can set only the ones it changes:
    #   config.queue_names = { purge: :low_priority }
    attr_reader :queue_names

    # How Dam::WatchedFolderSchedulerJob repeats:
    #   :self_enqueue  each run enqueues the next one 30 seconds later (start it once, e.g.
    #                  from an initializer)
    #   :external      each run is a single pass; the host schedules it, e.g. a Solid Queue
    #                  recurring task or cron
    attr_accessor :watched_folder_scheduler

    # Directories watched folders may point into (strings). nil (the default) allows any
    # path the app can read; set it when users must not be able to import arbitrary server
    # files, e.g. config.watched_folder_roots = [ "/watched" ].
    attr_accessor :watched_folder_roots

    # false (default): watched folders are drop folders — each file is moved into the DAM
    # (deleted from the folder after import). true: originals are left in place (e.g. a
    # read-only NAS archive); files already imported are recognized by their path.
    attr_accessor :watched_folder_keep_originals

    # Seconds a file in a watched folder must go unmodified before it is imported, so that a
    # file still being copied in (over SMB, WebDAV, ...) is left for a later scan. Default 10.
    attr_accessor :watched_file_settle_seconds

    # Network drops: people upload into a watched folder over the network (the host serves
    # WebDAV, for example). Each upload goes to <drop_root>/<folder id>/<user id>/, which
    # the scanner reads as well as the folder's own path, crediting each file to that user
    # and always deleting it after import. nil (the default) turns network drops off.
    attr_accessor :drop_root

    # ->(tenant) { nil or "reason" }: why network drops can't be turned on (for example, the
    # site isn't served over HTTPS). The reason is shown as the validation error.
    attr_accessor :network_drops_unavailable_reason

    # ->(watched_folder) { "https://..." or nil }: the address people connect to, included as
    # dav_url in the watched folder JSON when the folder has network drops on.
    attr_accessor :dav_url_for

    # Uploads in pieces (POST /uploads): the folder where pieces are kept until the file is
    # complete. It must be shared by the web and job processes (Dam::AssetUploadJob reads it),
    # also when finished files go to S3. nil (the default): storage/dam_uploads in the app.
    attr_accessor :upload_root

    # -> { Integer }: bytes that must stay free where pieces are kept. An upload that would go
    # below it is refused with 507 before any bytes are sent. Default 1 GB.
    attr_accessor :upload_reserve_bytes

    # -> { true/false }: whether uploads go straight to the S3 bucket Active Storage uses, as
    # multipart uploads the sender PUTs to signed links, instead of through this app. Only
    # turn it on when browsers can reach the bucket and its CORS rule allows PUT from the app's
    # address and exposes the ETag header. Ignored when storage isn't S3. Default: off.
    attr_accessor :upload_to_bucket

    # The bucket's address as browsers reach it, when it differs from the one this app uses
    # (e.g. http://minio:9000 inside Docker, https://files.example.org outside). Part links
    # are signed for it. nil (the default): the storage service's own endpoint.
    attr_accessor :upload_bucket_endpoint

    # AI auto-tagging provider. nil (the default) builds one from ENV (DAM_AI_PROVIDER,
    # DAM_AI_MODEL, DAM_AI_API_KEY, DAM_AI_BASE_URL; see Dam::Ai::Providers.from_env).
    # Otherwise :openai, :openai_compatible or :anthropic (configured from ENV), or any
    # object that implements Dam::Ai::Providers::Base#analyze_image.
    attr_accessor :ai_provider

    # ->(&request) { request.call }: wraps every AI request, e.g. for rate limiting.
    attr_accessor :ai_request_wrapper
    # Exception classes (or names) raised by ai_request_wrapper that are worth retrying.
    attr_accessor :ai_retryable_errors

    def initialize
      @tenant_class = "Tenant"
      @user_class = "User"
      @parent_controller = "ActionController::API"
      @current_tenant = -> { Dam::Current.tenant }
      @set_current_tenant = ->(tenant) { Dam::Current.tenant = tenant }
      @current_user = -> { Dam::Current.user }
      @set_current_user = ->(user) { Dam::Current.user = user }
      @authenticate_token = ->(_token) { nil }
      @tenant_for_request = ->(user, _request) { user.try(:tenant) }
      @stream_url_strategy = :auto
      @stream_url_ttl = 15.minutes
      @stream_token_ttl = 2.hours
      @stream_token_secret = nil
      @stream_token_user = lambda do |user_id, tenant|
        user = Dam.config.find_tenant_user.call(tenant, user_id)
        user unless user.try(:disabled?)
      rescue ActiveRecord::RecordNotFound
        nil
      end
      @accept_session_token_in_query = false
      @stream_allowed_origins = []
      @find_tenant_user = ->(tenant, user_id) { tenant.users.find(user_id) }
      @import_user_for = ->(tenant) { tenant.users.first }
      @soft_delete_enabled = -> { false }
      @asset_retention_days = -> { 30 }
      @storage_service_for = ->(_kind) { nil }
      @watermark_for = ->(_tenant) { nil }
      @serialize_user = ->(user) { { id: user.id } }
      @serialize_tenant = ->(tenant) { { id: tenant.id } }
      @asset_serializer_extensions = []
      @face_collection_prefix = -> { ENV.fetch("AWS_REKOGNITION_COLLECTION_ID", "dam-faces") }
      @ai_request_wrapper = ->(&request) { request.call }
      @ai_retryable_errors = []
      @queue_names = DEFAULT_QUEUE_NAMES.dup
      @watched_folder_scheduler = :self_enqueue
      @watched_folder_keep_originals = false
      @watched_file_settle_seconds = 10
      @drop_root = nil
      @network_drops_unavailable_reason = ->(_tenant) { nil }
      @dav_url_for = ->(_watched_folder) { nil }
      @ai_provider = nil
      @upload_root = nil
      @upload_reserve_bytes = -> { 1.gigabyte }
      @upload_to_bucket = -> { false }
      @upload_bucket_endpoint = nil
    end

    def queue_names=(names)
      @queue_names = DEFAULT_QUEUE_NAMES.merge(names.to_h.transform_keys(&:to_sym))
    end

    def queue_name(kind)
      queue_names.fetch(kind.to_sym)
    end
  end

  class << self
    def config
      @config ||= Configuration.new
    end

    def configure
      yield config
    end

    def tenant_class_name = config.tenant_class.to_s
    def user_class_name = config.user_class.to_s
    def tenant_class = tenant_class_name.constantize
    def user_class = user_class_name.constantize

    def current_tenant = config.current_tenant.call
    def current_user = config.current_user.call

    def current_tenant=(tenant)
      config.set_current_tenant.call(tenant)
    end

    def current_user=(user)
      config.set_current_user.call(user)
    end

    # True when AI auto-tagging is switched on and a provider is configured.
    def ai_tagging_enabled?
      ENV.fetch("DAM_AI_AUTO_TAG_ENABLED", "true").to_s.downcase.in?(%w[true 1 yes]) &&
        Dam::Ai::Providers.configured?
    end

    # True when face detection (AWS Rekognition) is switched on. Credentials come from
    # AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY or the AWS default chain (e.g. an IAM role).
    def face_detection_enabled?
      ENV.fetch("DAM_FACE_DETECTION_ENABLED", "false").to_s.downcase.in?(%w[true 1 yes])
    end

    # Optional features add-ons provide, for the host to report to API clients:
    #   Dam.feature_flags[:desktop_sync] = true
    def feature_flags
      @feature_flags ||= {}
    end

    # Publishes a DAM event ("#{name}.dam") to ActiveSupport::Notifications subscribers.
    def instrument(name, payload = {}, &block)
      ActiveSupport::Notifications.instrument("#{name}.dam", payload, &block)
    end

    # Like instrument, for changes that are already committed: a failing subscriber is logged.
    def announce(name, payload)
      instrument(name, payload)
    rescue StandardError => e
      Rails.logger.error "#{name}.dam subscriber failed: #{e.message}"
    end
  end
end
