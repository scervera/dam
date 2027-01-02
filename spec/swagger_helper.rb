require "rails_helper"
require "rswag/specs"

# Builds swagger/v1/openapi.yaml from spec/openapi (run `bundle exec rake openapi`).
module OpenapiSchemas
  module_function

  STRING = { type: :string }.freeze
  INTEGER = { type: :integer }.freeze
  NUMBER = { type: :number }.freeze
  BOOLEAN = { type: :boolean }.freeze
  TIME = { type: :string, format: "date-time" }.freeze
  ANY_OBJECT = { type: :object, additionalProperties: true }.freeze

  # Every property is always present, except those named in optional.
  def object(properties, optional: [])
    required = (properties.keys - optional).map(&:to_s)
    { type: :object, properties: properties, required: required.presence }.compact
  end

  def list(items) = { type: :array, items: items }
  def ref(name) = { "$ref" => "#/components/schemas/#{name}" }
  def nullable(schema) = schema.merge(nullable: true)
  def data(schema) = object({ data: schema })
  def dimensions = nullable(object({ width: INTEGER, height: INTEGER }))

  def shared_asset_attributes
    {
      name: STRING, file_size: INTEGER, created_at: TIME, updated_at: TIME,
      image_width: nullable(INTEGER), image_height: nullable(INTEGER), exif_data: nullable(ANY_OBJECT),
      checksum: nullable(STRING).merge(description: "Base64 MD5 of the original file"),
      byte_size: nullable(INTEGER),
      file_url: nullable(STRING),
      download_url: STRING.merge(description: "The stream endpoint; needs the Authorization header. Browsers use GET /assets/{id}/stream_url"),
      thumbnail_url: nullable(STRING), preview_url: nullable(STRING), poster_frame_url: nullable(STRING),
      file_type: nullable(STRING).merge(description: "MIME type"), content_type: nullable(STRING),
      file_category: nullable(STRING).merge(description: "image, video, audio, pdf or document"),
      download_filename: nullable(STRING).merge(description: "What a download should be called; for a document, also the filename a new version must have"),
      versionable: BOOLEAN.merge(description: "A document or design file: it has versions and can be checked out"),
      version: INTEGER.merge(description: "The number of the latest version, which the asset's own file is"),
      checked_out_by: nullable(ANY_OBJECT), checked_out_at: nullable(TIME),
      checked_out_version: nullable(INTEGER).merge(description: "The version they took"),
      video_dimensions: dimensions
    }
  end

  def grid_attributes
    shared_asset_attributes.merge(deleted_at: nullable(TIME), purge_after: nullable(TIME), user_id: INTEGER,
                                  image_dimensions: dimensions, parent_asset_id: nullable(INTEGER))
  end

  def full_attributes
    shared_asset_attributes.merge(
      description: nullable(STRING), file_size_formatted: STRING, filename: nullable(STRING), visibility_level: STRING,
      auto_imported: nullable(BOOLEAN), original_path: nullable(STRING), parent_asset_id: nullable(STRING),
      lineage_id: STRING, derivative_kind: STRING, is_derivative: BOOLEAN
    )
  end

  def asset_resource(attributes)
    related = ->(schema) { nullable(object({ data: schema })) }
    object({ id: STRING, type: STRING, attributes: object(attributes),
             relationships: object({ user: related[ANY_OBJECT], tenant: related[ANY_OBJECT], tags: related[list(ref(:Tag))] }) })
  end

  def identifier = object({ id: STRING, type: STRING })

  def smart_folder_attributes
    { name: STRING, description: nullable(STRING), tag_criteria: STRING, tag_names: list(STRING), active: BOOLEAN,
      sort_order: INTEGER, visibility_level: STRING, match_logic: STRING, color: nullable(STRING),
      pinned_to_sidebar: BOOLEAN, shared_user_ids: list(INTEGER), group_id: nullable(INTEGER), user_id: INTEGER,
      tenant_id: INTEGER, asset_count: INTEGER, created_at: TIME, updated_at: TIME }
  end

  def all
    user = object({ id: INTEGER, email: STRING })
    page_meta = { current_page: INTEGER, total_pages: INTEGER, total_count: INTEGER, per_page: INTEGER }
    drop_zone = {
      id: INTEGER, name: STRING, description: nullable(STRING), owner: user, preset_tags: list(STRING),
      accepted_file_types: list(STRING), is_active: BOOLEAN, settings: ANY_OBJECT, file_count: INTEGER,
      subscriber_count: INTEGER, created_at: TIME, updated_at: TIME,
      recent_files: nullable(list(ref(:DropZoneFile)))
    }
    {
      Error: { type: :object, properties: { error: STRING }, required: [ "error" ], additionalProperties: true },
      Message: object({ message: STRING }),
      PageMeta: object(page_meta),
      Tag: object({ id: INTEGER, name: STRING, created_at: TIME, updated_at: TIME }),
      Asset: object({ id: INTEGER, **full_attributes, user: nullable(ANY_OBJECT), tenant: nullable(ANY_OBJECT),
                      tags: list(ref(:Tag)), included: list(ref(:Tag)),
                      duplicate: BOOLEAN.merge(description: "In the answer to POST /assets: the library already had the file (200), and this is the asset that has it") },
                    optional: [ :included, :duplicate ]),
      AssetListItem: asset_resource(grid_attributes),
      AssetResource: asset_resource(full_attributes),
      AssetList: object({ data: list(ref(:AssetListItem)), included: list(ref(:Tag)),
                          meta: object(page_meta.merge(has_next_page: BOOLEAN, has_prev_page: BOOLEAN)) }),
      TaggedAsset: object({ data: ref(:AssetResource), included: list(ref(:Tag)), message: STRING }, optional: [ :message ]),
      AssetVersion: object({ number: INTEGER, current: BOOLEAN, created_at: TIME, user: nullable(ANY_OBJECT), note: nullable(STRING),
                             restored_from: nullable(INTEGER).merge(description: "The older version this one brought back"),
                             filename: nullable(STRING), content_type: nullable(STRING), byte_size: nullable(INTEGER),
                             checksum: nullable(STRING), thumbnail_url: nullable(STRING), preview_url: nullable(STRING) }),
      LineageAsset: object({ id: STRING, parent_asset_id: nullable(STRING), lineage_id: STRING, derivative_kind: STRING,
                             relation: STRING, name: STRING, file_type: nullable(STRING), created_at: TIME,
                             thumbnail_url: nullable(STRING), file_url: nullable(STRING) }),
      Face: object({ id: INTEGER, bounding_box: ANY_OBJECT, confidence: nullable(NUMBER), person_id: nullable(INTEGER),
                     person_name: nullable(STRING),
                     suggested_matches: list(object({ person_id: INTEGER, person_name: STRING, confidence: NUMBER })) }),
      FacePerson: object({ id: INTEGER, name: STRING, face_count: INTEGER, thumbnail_asset_id: nullable(INTEGER),
                           created_at: TIME, updated_at: TIME }),
      Collection: object({ id: STRING, type: STRING,
                           attributes: object({ id: INTEGER, name: STRING, description: nullable(STRING),
                                                is_public: BOOLEAN, created_at: TIME, updated_at: TIME,
                                                created_at_formatted: STRING, updated_at_formatted: STRING,
                                                asset_count: INTEGER, asset_ids: list(INTEGER) }),
                           relationships: object({ user: data(identifier) }) }),
      SmartFolder: object({ id: INTEGER, attributes: object(smart_folder_attributes) }),
      Group: object({ data: ref(:GroupResource),
                      included: list(object({ id: STRING, type: STRING, attributes: object({ email: STRING }) })) },
                    optional: [ :included ]),
      GroupResource: object({ id: STRING, type: STRING,
                              attributes: object({ name: STRING, description: nullable(STRING),
                                                   created_at: TIME, updated_at: TIME, owner_id: INTEGER,
                                                   member_count: INTEGER, smart_folder_count: INTEGER }),
                              relationships: object({ members: data(list(identifier)) }) }),
      DropZone: object(drop_zone),
      Upload: object({ id: INTEGER, status: STRING.merge(enum: %w[receiving finishing done failed]),
                       destination: STRING.merge(enum: %w[server bucket],
                                                 description: "server: PUT pieces to /uploads/{id}/piece. bucket: PUT parts to links from /uploads/{id}/part_url"),
                       piece_size: INTEGER.merge(description: "server: the most bytes one piece may carry. bucket: the size of every part but the last"),
                       byte_size: INTEGER,
                       received_bytes: INTEGER.merge(description: "Where the next piece starts"),
                       asset_id: nullable(INTEGER).merge(description: "The asset, once done"),
                       duplicate: BOOLEAN.merge(description: "The library already had the file: asset_id is the asset that has it"),
                       checksum_wanted: BOOLEAN.merge(description: "In the answer to POST /uploads: the library has a file of this size, so POST /uploads/{id}/checksum may save sending it"),
                       version: nullable(INTEGER).merge(description: "Of a check-in: the document's version now (with duplicate, the file hadn't changed). Of a duplicate: the asset's version that has the file"),
                       error: nullable(STRING).merge(description: "Why it failed"),
                       error_code: nullable(STRING).merge(description: "Why a check-in failed: checked_out, newer_version, filename_mismatch, not_versionable, invalid_file or deleted"),
                       parts: list(object({ part_number: INTEGER, etag: STRING, size: INTEGER }))
                         .merge(description: "Bucket uploads still arriving: the parts the bucket has") },
                     optional: [ :parts, :checksum_wanted ]),
      DropZoneFile: object({ id: INTEGER,
                             asset: object({ id: INTEGER, name: STRING, filename: STRING, file_size: INTEGER,
                                             file_size_formatted: STRING, content_type: STRING, file_type: STRING,
                                             download_url: STRING, thumbnail_url: nullable(STRING) }),
                             uploaded_by: user, uploaded_at: TIME, metadata: ANY_OBJECT,
                             duplicate: BOOLEAN.merge(description: "In the answer to an upload: the library already had the file") },
                           optional: [ :duplicate ]),
      WatchedFolder: object({ id: INTEGER, name: STRING, path: STRING, scan_frequency_value: INTEGER,
                              scan_frequency_unit: STRING, active: BOOLEAN, max_file_size_bytes: INTEGER,
                              auto_tags: nullable(STRING), last_scanned_at: nullable(TIME), next_scan_at: nullable(TIME),
                              total_files_found: INTEGER, total_files_processed: INTEGER, total_errors: INTEGER,
                              created_at: TIME, updated_at: TIME, can_scan: BOOLEAN, scan_frequency_display: STRING,
                              max_file_size_display: STRING, auto_tag_names: list(STRING),
                              unread_notifications_count: INTEGER, network_drops: BOOLEAN,
                              drop_access: STRING.merge(enum: %w[writers groups]), drop_group_ids: list(INTEGER),
                              dav_slug: STRING, dav_url: nullable(STRING), quarantined_count: INTEGER }),
      QuarantinedDrop: object({ id: STRING, name: STRING, kind: STRING.merge(enum: %w[folder file]), size: INTEGER, dropped_at: TIME,
                                watched_folder: object({ id: INTEGER, name: STRING }), dropped_by: nullable(ANY_OBJECT) },
                              optional: [ :dropped_by ]),
      DuplicateDrop: object({ id: INTEGER, name: STRING, asset_id: INTEGER, asset_name: STRING, dropped_at: TIME }),
      DuplicateGroup: object({ key: STRING.merge(description: "Names the group when merging it"), byte_size: INTEGER, count: INTEGER,
                               extra_bytes: INTEGER.merge(description: "What all copies but one take"),
                               blocked: nullable(STRING).merge(description: "Why it can't be merged: versions (several copies have a version " \
                                                                            "history) or checked_out (a copy that would go is checked out)"),
                               keep_id: INTEGER.merge(description: "The asset that merging keeps"), assets: list(ref(:Asset)) }),
      FolderScan: object({ id: INTEGER, watched_folder_id: INTEGER, started_at: TIME, completed_at: nullable(TIME),
                           files_found: INTEGER, files_processed: INTEGER, files_skipped: INTEGER, errors_count: INTEGER,
                           error_details: nullable(STRING), status: STRING, created_at: TIME, updated_at: TIME,
                           duration: nullable(NUMBER), success_rate: NUMBER, error_rate: NUMBER }),
      WatchedFolderNotification: object({ id: INTEGER, watched_folder_id: INTEGER, type: STRING, title: STRING,
                                          message: STRING, file_path: nullable(STRING), status: STRING,
                                          metadata: nullable(ANY_OBJECT), created_at: TIME, updated_at: TIME,
                                          time_ago: STRING })
    }
  end
end

# Describes one operation: the documented response and, for every operation, the 401.
#   endpoint :get, "List tags", id: "listTags", returns: ref(:Tag), query: { page: INTEGER }
# The block adds lets and hooks for the successful request. `form: true` sends `takes` as
# multipart; its schema lists the encoded field names. `needs` names required query parameters.
module OpenapiEndpoint
  include OpenapiSchemas

  def endpoint(verb, summary, id:, tag:, returns: nil, status: 200, takes: nil, form: nil, query: {}, needs: [], about: nil, &setup)
    public_send(verb, summary) do
      tags tag
      operationId id
      produces "application/json"
      description about if about
      query.each do |name, schema|
        parameter name: name, in: :query, required: needs.include?(name), schema: schema.except(:description), **schema.slice(:description)
      end
      if takes
        consumes(form ? "multipart/form-data" : "application/json")
        parameter name: form || :body, in: form ? :formData : :body, required: true, schema: takes
      end

      response status.to_s, Rack::Utils::HTTP_STATUS_CODES.fetch(status) do
        schema returns if returns
        class_exec(&setup) if setup
        run_test!
      end

      response "401", "Unauthorized" do
        schema ref(:Error)
        class_exec(&setup) if setup
        let(:Authorization) { "" }
        run_test!
      end
    end
  end
end

RSpec.configure do |config|
  config.extend OpenapiEndpoint, file_path: %r{/spec/openapi/}
  config.define_derived_metadata(file_path: %r{/spec/openapi/}) { |metadata| metadata[:type] = :request }
  config.openapi_root = File.expand_path("../swagger", __dir__)
  config.openapi_format = :yaml
  config.openapi_specs = {
    "v1/openapi.yaml" => {
      openapi: "3.0.3",
      info: {
        title: "DAM API", version: Dam::VERSION,
        description: "The dam gem's JSON API. Host applications decide how users sign in, may add asset " \
                     "attributes, and choose the fields of an asset's user and tenant."
      },
      servers: [ { url: "{host}/api/v1", variables: { host: { default: "http://localhost:3000" } } } ],
      security: [ { bearerAuth: [] } ],
      paths: {},
      components: {
        securitySchemes: { bearerAuth: { type: :http, scheme: :bearer } },
        schemas: OpenapiSchemas.all
      }
    }
  }
end
