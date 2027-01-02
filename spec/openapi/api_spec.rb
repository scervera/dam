require "swagger_helper"

RSpec.describe "DAM API" do
  extend OpenapiEndpoint
  # Short names for the schema types (constants don't resolve inside describe blocks).
  string, integer, time = OpenapiSchemas::STRING, OpenapiSchemas::INTEGER, OpenapiSchemas::TIME
  boolean, any = OpenapiSchemas::BOOLEAN, OpenapiSchemas::ANY_OBJECT
  paging = { page: integer, per_page: integer }
  text = ->(schema, description) { schema.merge(description: description) }

  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant, role: "admin") }
  let(:member) { create_user(tenant) }
  let(:Authorization) { "Bearer #{user.api_token}" }
  let(:upload_file) { Rack::Test::UploadedFile.new(StringIO.new("#{DamSpecHelpers::PNG}new"), "image/png", original_filename: "up.png") }

  let!(:an_asset) { create_asset(user).tap { _1.add_tag("sermon") } }
  let(:a_tag) { Dam::Tag.find_by!(name: "sermon", tenant: tenant) }
  let(:a_collection) { Dam::Collection.create!(name: "Covers", user: user, tenant: tenant, is_public: true).tap { _1.add_asset(an_asset) } }
  let(:a_smart_folder) { Dam::SmartFolder.create!(name: "Sermons", tag_criteria: "sermon", user: user, tenant: tenant, visibility_level: "global") }
  let(:a_group) { Dam::Group.create!(name: "Media", owner: user, tenant: tenant).tap { _1.add_member(member) } }
  let(:a_drop_zone) do
    Dam::DropZone.create!(name: "Event", owner: user, tenant: tenant).tap do |zone|
      Dam::DropZoneFile.create!(drop_zone: zone, asset: an_asset, uploaded_by: user, uploaded_at: Time.current)
    end
  end
  let(:a_watched_folder) do
    Dam::WatchedFolder.create!(name: "Inbox", path: Dir.tmpdir, scan_frequency_value: 5, scan_frequency_unit: "minutes",
                               max_file_size_bytes: 10.megabytes, tenant: tenant)
  end
  let(:a_quarantined_drop) do
    allow(Dam.config).to receive(:drop_root).and_return(Dir.mktmpdir)
    quarantine = Dam::DropQuarantine.new(a_watched_folder)
    path = File.join(a_watched_folder.drop_dir_for(user), "data.xyz")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "x")
    quarantine.take(path)
    quarantine.items.sole
  end
  let(:a_person) { Dam::FacePerson.create!(name: "Ana", tenant: tenant) }
  let(:a_face) { Dam::FaceDetection.create!(asset: an_asset, tenant: tenant, bounding_box: { left: 0.1 }) }

  # --- Assets
  filters = {
    q: text[string, "Matches names, tags and people"], category: text[string, "image, video, audio or document"],
    file_type: text[string, "MIME type"], tag: text[string, "Tag name, in any case"],
    "tag_ids[]": text[list(integer), "Assets with any of these tags"],
    updated_since: text[time, "Only assets changed at or after this time, ordered by updated_at and id. Deletions are not listed."],
    order: text[string.merge(enum: [ "updated_at,id" ]), "Default: by id"]
  }

  path "/assets" do
    endpoint :get, "List assets", id: "listAssets", tag: "Assets", returns: ref(:AssetList), query: paging.merge(filters)
    endpoint :post, "Upload an asset", id: "createAsset", tag: "Assets", status: 201, returns: ref(:Asset), form: :asset,
             takes: object({ "asset[name]": string, "asset[file]": { type: :string, format: :binary },
                             "asset[description]": string, "asset[tag_names][]": list(string) },
                           optional: [ :"asset[description]", :"asset[tag_names][]" ]) do
      let(:asset) { { name: "up.png", file: upload_file } }
    end
  end

  path "/assets/search" do
    endpoint :get, "Search assets", id: "searchAssets", tag: "Assets", returns: ref(:AssetList), query: paging.merge(filters)
  end

  path "/assets/recycle_bin" do
    endpoint :get, "List assets in the recycle bin", id: "listRecycleBin", tag: "Assets", returns: ref(:AssetList), query: paging do
      before { an_asset.soft_delete! }
    end
  end

  path "/assets/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }

    endpoint :get, "Show an asset", id: "getAsset", tag: "Assets", returns: ref(:Asset)
    endpoint :patch, "Change an asset", id: "updateAsset", tag: "Assets", returns: ref(:Asset),
             takes: object({ asset: object({ name: string, description: string }, optional: [ :name, :description ]) }) do
      let(:body) { { asset: { name: "new.png" } } }
    end
    endpoint :delete, "Delete an asset", id: "deleteAsset", tag: "Assets",
             returns: object({ message: string, purge_after: time }, optional: [ :purge_after ]),
             about: "Moves it to the recycle bin when the host has one; purge_after is when it leaves there."
  end

  {
    restore: [ :post, "Restore from the recycle bin", "restoreAsset", :Asset ],
    purge: [ :delete, "Delete permanently from the recycle bin", "purgeAsset", :Message ]
  }.each do |action, (verb, summary, operation, returned)|
    path "/assets/{id}/#{action}" do
      parameter name: :id, in: :path, schema: integer
      let(:id) { an_asset.tap(&:soft_delete!).id }
      endpoint verb, summary, id: operation, tag: "Assets", returns: ref(returned)
    end
  end

  # --- Document versions
  let(:a_document) do
    Dam.current_tenant = tenant
    asset = Dam::Asset.new(name: "Brochure.pdf", tenant: tenant, user: user)
    asset.file.attach(io: StringIO.new(DesignFiles.pdf), filename: "Brochure.pdf", content_type: "application/pdf")
    asset.tap(&:save!)
  end
  let(:a_changed_document) do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("#{DesignFiles.pdf}% 2"), filename: "Brochure.pdf")
    Dam::DocumentVersions.check_in(a_document, blob, user: user, filename: "Brochure.pdf", note: "New prices")
    a_document
  end

  path "/assets/{id}/check_out" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_document.id }
    endpoint :post, "Check out a document", id: "checkOutAsset", tag: "Versions", returns: ref(:Asset),
             about: "Keeps others from checking in until you check in or release it. Download the file as usual. 409 (code checked_out) " \
                    "when someone else has it; 422 (code not_versionable) for files that aren't documents or design files. To check in, " \
                    "POST /uploads with check_in_asset_id: the filename must be the document's (422, code filename_mismatch, with expected_filename)."
  end

  path "/assets/{id}/release" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_document.tap { Dam::DocumentVersions.check_out(_1, user) }.id }
    endpoint :post, "Release a checkout without a new version", id: "releaseAsset", tag: "Versions", returns: ref(:Asset),
             about: "Your own; admins and owners can release anyone's."
  end

  path "/assets/{id}/versions" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_changed_document.id }
    endpoint :get, "List a document's versions", id: "listAssetVersions", tag: "Versions", returns: object({ versions: list(ref(:AssetVersion)) }),
             about: "Newest first. Download an older one with ?version= on GET /assets/{id}/stream or /stream_url."
  end

  path "/assets/{id}/versions/{number}" do
    parameter name: :id, in: :path, schema: integer
    parameter name: :number, in: :path, schema: integer
    let(:id) { a_changed_document.id }
    let(:number) { 1 }
    delete "Delete an older version for good" do
      tags "Versions"
      operationId "deleteAssetVersion"
      description "Admins and owners. 422 (code current_version) for the latest version."
      response("204", "No Content") { run_test! }
      response "401", "Unauthorized" do
        schema ref(:Error)
        let(:Authorization) { "" }
        run_test!
      end
    end
  end

  path "/assets/{id}/versions/{number}/restore" do
    parameter name: :id, in: :path, schema: integer
    parameter name: :number, in: :path, schema: integer
    let(:id) { a_changed_document.id }
    let(:number) { 1 }
    endpoint :post, "Make an older version the latest again", id: "restoreAssetVersion", tag: "Versions", returns: ref(:Asset),
             about: "Adds it as a new version, so nothing is lost. 409 (code checked_out) while someone else has the document checked out."
  end

  path "/assets/{id}/stream_url" do
    parameter name: :id, in: :path, schema: integer
    parameter name: :version, in: :query, required: false, schema: integer, description: "An older version of a document"
    let(:id) { an_asset.id }
    endpoint :get, "Get a short-lived URL that streams the original file", id: "getAssetStreamUrl", tag: "Assets",
             about: "For <video> and <audio> elements, which can't send an Authorization header. The URL is either " \
                    "a presigned storage URL or GET /assets/{id}/stream?st=<stream token>, valid until expires_at " \
                    "and only for this asset. Fetch a new one when it expires.",
             returns: object({ url: string, expires_at: time })
  end

  path "/assets/{id}/stream" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }

    get "Download or stream the original file" do
      tags "Assets"
      operationId "streamAsset"
      description "Authenticate with the Authorization header, or with ?st=, the stream token in a URL from " \
                  "GET /assets/{id}/stream_url (for <video> and <audio> elements). A login token in ?token= is " \
                  "rejected unless the host turns on accept_session_token_in_query. Supports single byte ranges; " \
                  "send the ETag as If-Range to resume a download."
      produces "application/octet-stream"
      parameter name: :st, in: :query, required: false, schema: string,
                description: "Stream token for this asset, from GET /assets/{id}/stream_url"
      parameter name: :version, in: :query, required: false, schema: integer, description: "An older version of a document"
      parameter name: :Range, in: :header, required: false, schema: string
      parameter name: :"If-Range", in: :header, required: false, schema: string

      { 200 => nil, 206 => "bytes=0-9" }.each do |status, requested|
        response status.to_s, Rack::Utils::HTTP_STATUS_CODES.fetch(status) do
          schema type: :string, format: :binary
          header "ETag", schema: string
          header "Content-Range", schema: string if requested
          let(:Range) { requested } if requested

          # Not run_test!, which would parse the file as JSON.
          it "sends the file" do |example|
            submit_request(example.metadata)
            expect(response).to have_http_status(status)
            expect(response.headers).to include(*example.metadata[:response][:headers].keys)
          end
        end
      end
      response("401", "Unauthorized") do
        let(:Authorization) { "" }
        run_test!
      end
      response("416", "Range Not Satisfiable") do
        let(:Range) { "bytes=99999-" }
        run_test!
      end
    end
  end

  path "/assets/{id}/watermarked" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }

    get "Download a copy of an image with the tenant's watermark" do
      tags "Assets"
      operationId "downloadWatermarkedAsset"
      description "Stamps the watermark the host sets up (Dam.config.watermark_for) onto a copy of the image and " \
                  "sends it as an attachment. Nothing is stored and the original is unchanged. JPEG, PNG and WebP " \
                  "files keep their format; other images come back as JPEG (GIF as PNG). 404 when the tenant has " \
                  "no watermark; 422 for files that aren't images."
      produces "image/jpeg", "image/png", "image/webp"
      before do
        logo = DamSpecHelpers::PNG
        allow(Dam.config).to receive(:watermark_for).and_return(->(_) { { image: logo, opacity: 0.5, scale: 0.2, position: "center" } })
      end

      response "200", "OK" do
        schema type: :string, format: :binary
        # Not run_test!, which would parse the image as JSON.
        it "sends the image" do |example|
          submit_request(example.metadata)
          expect(response).to have_http_status(:ok)
          expect(response.headers["Content-Disposition"]).to include("attachment")
        end
      end
      response("401", "Unauthorized") do
        let(:Authorization) { "" }
        run_test!
      end
      response("404", "No watermark is set up") do
        before { allow(Dam.config).to receive(:watermark_for).and_return(->(_) { nil }) }
        run_test!
      end
    end
  end

  path "/assets/{id}/add_tag" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }
    endpoint :post, "Tag an asset", id: "addAssetTag", tag: "Assets", returns: ref(:TaggedAsset), takes: object({ tag_name: string }),
             about: "Adds the tenant's tag with this name, ignoring case; if there is none, creates one spelled as given. " \
                    "422 when the name is not a valid tag name." do
      let(:body) { { tag_name: "easter" } }
    end
  end

  path "/assets/{id}/remove_tag" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }
    endpoint :delete, "Remove a tag from an asset", id: "removeAssetTag", tag: "Assets", returns: ref(:TaggedAsset), query: { tag_id: integer }, needs: [ :tag_id ] do
      let(:tag_id) { a_tag.id }
    end
  end

  path "/assets/{id}/derivatives" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }
    operations = object({ crop: object({ x: integer, y: integer, width: integer, height: integer }).except(:required),
                          resize: object({ width: integer, height: integer, mode: string }).except(:required),
                          rotate: object({ degrees: OpenapiSchemas::NUMBER }) }).except(:required)
    endpoint :post, "Create an edited copy of an image", id: "createAssetDerivative", tag: "Assets", status: 201, returns: ref(:Asset),
             takes: object({ derivative: object({ name: string, description: string, copy_tags: boolean, derivative_kind: string,
                                                  output: object({ format: string, quality: integer }).except(:required), operations: },
                                                optional: [ :name, :description, :copy_tags, :derivative_kind, :output ]) }) do
      let(:body) { { derivative: { operations: { rotate: { degrees: 90 } } } } }
    end
  end

  path "/assets/{id}/lineage" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }
    relatives = %i[ancestors siblings descendants relatives].index_with { list(ref(:LineageAsset)) }
    endpoint :get, "List the copies an asset comes from and has", id: "getAssetLineage", tag: "Assets",
             returns: object({ lineage_id: string, root_asset_id: string, current_asset_id: string, **relatives }) do
      before { Dam::Asset.last.dup.tap { |copy| copy.file.attach(an_asset.file.blob) }.update!(parent_asset: an_asset, lineage_id: an_asset.id.to_s) }
    end
  end

  path "/assets/{id}/generate_poster_frame" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_asset.id }
    endpoint :post, "Use a video frame as the thumbnail", id: "generatePosterFrame", tag: "Assets", returns: ref(:TaggedAsset),
             takes: object({ timestamp: OpenapiSchemas::NUMBER }) do
      let(:body) { { timestamp: 1.5 } }
      before do
        an_asset.file.blob.update!(content_type: "video/mp4", filename: "clip.mp4")
        allow_any_instance_of(Dam::Asset).to receive(:generate_video_thumbnail)
      end
    end
  end

  { auto_tag: [ "Suggest tags with AI", "autoTagAsset" ], detect_faces: [ "Detect faces", "detectAssetFaces" ] }.each do |action, (summary, operation)|
    path "/assets/{id}/#{action}" do
      parameter name: :id, in: :path, schema: integer
      let(:id) { an_asset.id }
      endpoint :post, summary, id: operation, tag: "Assets", status: 202, returns: ref(:Message) do
        before { allow(Dam).to receive(:ai_tagging_enabled?).and_return(true) }
      end
    end
  end

  path "/assets/{id}/faces" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_face.asset_id }
    endpoint :get, "List detected faces", id: "listAssetFaces", tag: "Assets", returns: object({ faces: list(ref(:Face)) })
  end

  # --- Tags
  path "/tags" do
    endpoint :get, "List tags", id: "listTags", tag: "Tags", query: paging, returns: object({ data: list(ref(:Tag)), meta: ref(:PageMeta) })
    endpoint :post, "Find or create a tag", id: "createTag", tag: "Tags", status: 201, returns: ref(:Tag),
             takes: object({ tag: object({ name: string }) }),
             about: "Returns the tenant's tag with this name, ignoring case; if there is none, creates one spelled as given. " \
                    "Tag names are unique per tenant regardless of case." do
      let(:body) { { tag: { name: "easter" } } }
    end
  end

  path "/tags/popular" do
    endpoint :get, "List the most used tags", id: "listPopularTags", tag: "Tags", query: { limit: integer }, returns: data(list(ref(:Tag)))
  end

  path "/tags/search" do
    endpoint :get, "Search tags", id: "searchTags", tag: "Tags", query: { q: string, limit: integer }, returns: data(list(ref(:Tag)))
  end

  path "/tags/{id}" do
    parameter name: :id, in: :path, schema: string, description: "Id or, to show a tag, its name"
    let(:id) { a_tag.id }
    endpoint :get, "Show a tag and its assets", id: "getTag", tag: "Tags", query: paging,
             returns: object({ tag: ref(:Tag), assets: list(ref(:Asset)) })
    endpoint :delete, "Delete a tag", id: "deleteTag", tag: "Tags", returns: ref(:Message)
  end

  # --- Collections
  collection_fields = object({ collection: object({ name: string, description: string, is_public: boolean }, optional: [ :name, :description, :is_public ]) })

  path "/collections" do
    endpoint :get, "List your collections", id: "listCollections", tag: "Collections", query: paging, returns: data(list(ref(:Collection))) do
      before { a_collection }
    end
    endpoint :post, "Create a collection", id: "createCollection", tag: "Collections", status: 201, returns: data(ref(:Collection)), takes: collection_fields do
      let(:body) { { collection: { name: "New", is_public: false } } }
    end
  end

  path "/collections/public_collections" do
    endpoint :get, "List public collections", id: "listPublicCollections", tag: "Collections", query: paging, returns: data(list(ref(:Collection))) do
      before { a_collection }
    end
  end

  path "/collections/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_collection.id }
    endpoint :get, "Show a collection", id: "getCollection", tag: "Collections", returns: data(ref(:Collection))
    endpoint :patch, "Change a collection", id: "updateCollection", tag: "Collections", returns: data(ref(:Collection)), takes: collection_fields do
      let(:body) { { collection: { name: "New" } } }
    end
    endpoint :delete, "Delete a collection", id: "deleteCollection", tag: "Collections", returns: ref(:Message)
  end

  { add_asset: [ :post, "Add an asset to a collection", "addCollectionAsset" ],
    remove_asset: [ :delete, "Remove an asset from a collection", "removeCollectionAsset" ] }.each do |action, (verb, summary, operation)|
    path "/collections/{id}/#{action}" do
      parameter name: :id, in: :path, schema: integer
      let(:id) { a_collection.id }
      endpoint verb, summary, id: operation, tag: "Collections", query: { asset_id: integer }, needs: [ :asset_id ], returns: ref(:Message) do
        let(:asset_id) { action == :add_asset ? create_asset(user).id : an_asset.id }
      end
    end
  end

  # --- Smart folders
  smart_folder_fields = object({ smart_folder: object(
    { name: string, description: string, tag_criteria: text[string, "Comma-separated tag names"], active: boolean,
      sort_order: integer, visibility_level: string.merge(enum: %w[personal group global]),
      match_logic: string.merge(enum: %w[any all]), color: string, pinned_to_sidebar: boolean, group_id: integer,
      shared_user_ids: list(integer) }
  ).except(:required) })

  path "/smart_folders" do
    endpoint :get, "List smart folders", id: "listSmartFolders", tag: "Smart folders", returns: data(list(ref(:SmartFolder))) do
      before { a_smart_folder }
    end
    endpoint :post, "Create a smart folder", id: "createSmartFolder", tag: "Smart folders", status: 201, returns: data(ref(:SmartFolder)), takes: smart_folder_fields do
      let(:body) { { smart_folder: { name: "New", tag_criteria: "sermon" } } }
    end
  end

  path "/smart_folders/sidebar" do
    endpoint :get, "List recent smart folders", id: "listSidebarSmartFolders", tag: "Smart folders", returns: data(list(ref(:SmartFolder))) do
      before { a_smart_folder }
    end
  end

  path "/smart_folders/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_smart_folder.id }
    endpoint :get, "Show a smart folder", id: "getSmartFolder", tag: "Smart folders", returns: data(ref(:SmartFolder))
    endpoint :patch, "Change a smart folder", id: "updateSmartFolder", tag: "Smart folders", returns: data(ref(:SmartFolder)), takes: smart_folder_fields do
      let(:body) { { smart_folder: { name: "New" } } }
    end
    endpoint :delete, "Delete a smart folder", id: "deleteSmartFolder", tag: "Smart folders", returns: ref(:Message)
  end

  path "/smart_folders/{id}/assets" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_smart_folder.id }
    endpoint :get, "List a smart folder's assets", id: "listSmartFolderAssets", tag: "Smart folders",
             query: filters.slice(:category), returns: object({ data: list(ref(:AssetResource)), included: list(ref(:Tag)) })
  end

  %w[pin unpin].each do |action|
    path "/smart_folders/{id}/#{action}" do
      parameter name: :id, in: :path, schema: integer
      let(:id) { a_smart_folder.id }
      endpoint :post, "#{action.capitalize} a smart folder", id: "#{action}SmartFolder", tag: "Smart folders", returns: data(ref(:SmartFolder))
    end
  end

  # --- Groups
  group_fields = object({ group: object({ name: string, description: string }).except(:required) })

  path "/groups" do
    endpoint :get, "List groups", id: "listGroups", tag: "Groups", returns: data(list(ref(:GroupResource))),
             about: "Every group in the tenant, by name." do
      before { a_group }
    end
    endpoint :post, "Create a group", id: "createGroup", tag: "Groups", status: 201, returns: ref(:Group), takes: group_fields,
             about: "Admins only. Names are unique per tenant regardless of case: a clash answers 422." do
      let(:body) { { group: { name: "New" } } }
    end
  end

  path "/groups/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_group.id }
    endpoint :get, "Show a group and its members", id: "getGroup", tag: "Groups", returns: ref(:Group)
    endpoint :patch, "Change a group", id: "updateGroup", tag: "Groups", returns: ref(:Group), takes: group_fields do
      let(:body) { { group: { name: "New" } } }
    end
    endpoint :delete, "Delete a group", id: "deleteGroup", tag: "Groups",
             returns: object({ unshared_smart_folders: integer }),
             about: "Admins only. Deletes the group and its memberships. Smart folders shared with it become " \
                    "personal (private to their creators, keeping shared users); unshared_smart_folders counts them. " \
                    "A group's smart_folder_count gives the number before deleting."
  end

  { add_member: [ :post, "Add a group member", "addGroupMember", { user_id: integer, role: string } ],
    remove_member: [ :delete, "Remove a group member", "removeGroupMember", { user_id: integer } ] }.each do |action, (verb, summary, operation, query)|
    path "/groups/{id}/#{action}" do
      parameter name: :id, in: :path, schema: integer
      let(:id) { a_group.id }
      endpoint verb, summary, id: operation, tag: "Groups", query: query, needs: [ :user_id ], returns: ref(:Group) do
        let(:user_id) { member.id }
      end
    end
  end

  # --- Drop zones
  drop_zone_fields = object({ drop_zone: object({ name: string, description: string, is_active: boolean, preset_tags: list(string),
                                                  settings: any, accepted_file_types: list(string) }).except(:required) })
  saved_drop_zone = object({ drop_zone: ref(:DropZone), message: string })

  path "/drop_zones" do
    endpoint :get, "List drop zones you own or follow", id: "listDropZones", tag: "Drop zones",
             returns: object({ drop_zones: list(ref(:DropZone)), meta: object({ total: integer, owned: integer, subscribed: integer }) }) do
      before { a_drop_zone }
    end
    endpoint :post, "Create a drop zone", id: "createDropZone", tag: "Drop zones", status: 201, returns: saved_drop_zone, takes: drop_zone_fields do
      let(:body) { { drop_zone: { name: "New" } } }
    end
  end

  path "/drop_zones/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_drop_zone.id }
    endpoint :get, "Show a drop zone", id: "getDropZone", tag: "Drop zones",
             returns: object({ drop_zone: ref(:DropZone), recent_files: list(ref(:DropZoneFile)) })
    endpoint :patch, "Change a drop zone", id: "updateDropZone", tag: "Drop zones", returns: saved_drop_zone, takes: drop_zone_fields do
      let(:body) { { drop_zone: { name: "New" } } }
    end
    endpoint :delete, "Delete a drop zone", id: "deleteDropZone", tag: "Drop zones", returns: ref(:Message)
  end

  path "/drop_zones/{id}/subscribe" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_drop_zone.id }
    subscription = object({ id: integer, drop_zone_id: integer, user_id: integer, notification_preferences: any, subscribed_at: time })
    endpoint :post, "Follow a drop zone", id: "subscribeToDropZone", tag: "Drop zones", returns: object({ subscription: subscription, message: string })
  end

  path "/drop_zones/{id}/unsubscribe" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_drop_zone.id }
    endpoint :delete, "Stop following a drop zone", id: "unsubscribeFromDropZone", tag: "Drop zones", returns: ref(:Message)
  end

  path "/drop_zones/{id}/files" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_drop_zone.id }
    endpoint :get, "List a drop zone's files", id: "listDropZoneFiles", tag: "Drop zones", query: paging,
             returns: object({ files: list(ref(:DropZoneFile)), meta: object({ total: integer, page: integer, per_page: integer, total_pages: integer }) })
  end

  path "/drop_zones/{id}/upload" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_drop_zone.id }
    endpoint :post, "Upload a file to a drop zone", id: "uploadToDropZone", tag: "Drop zones", form: :file,
             takes: object({ file: { type: :string, format: :binary } }),
             returns: object({ uploaded_files: list(ref(:DropZoneFile)), message: string, errors: list(string) }) do
      let(:file) { upload_file }
    end
  end

  # --- Uploads in pieces
  upload_fields = object({ upload: object(
    { filename: string, byte_size: integer, content_type: text[string, "What the sender says it is; the contents decide"],
      client_id: text[string, "Chosen by the sender: announcing the same file again resumes it"],
      name: string, description: string, tag_names: list(string), image_width: integer, image_height: integer,
      collection_id: text[integer, "One of the sender's collections"], drop_zone_id: integer,
      check_in_asset_id: text[integer, "Makes the file the next version of this document, instead of an asset"],
      note: text[string, "What changed (check-ins only)"],
      base_version: text[integer, "The version the sender started from: 409 (code newer_version) when there's a newer one. Send the latest version's number to go on anyway"] }, optional: []
  ).merge(required: %w[filename byte_size]) })
  let(:an_upload) { Dam::AssetUpload.create!(tenant: tenant, user: user, filename: "up.png", byte_size: DamSpecHelpers::PNG.bytesize) }
  around do |example|
    Dir.mktmpdir do |dir|
      Dam.config.upload_root = dir
      example.run
    ensure
      Dam.config.upload_root = nil
    end
  end

  path "/uploads" do
    endpoint :post, "Announce a file to upload in pieces", id: "createUpload", tag: "Uploads", status: 201,
             returns: ref(:Upload), takes: upload_fields,
             about: "Checks permission, the size limit and free space (507, code no_space) before any bytes are sent. " \
                    "Errors are { error, code }." do
      let(:body) { { upload: { filename: "up.png", byte_size: 68 } } }
    end
  end

  path "/uploads/same_names" do
    before { a_document }
    endpoint :post, "Find the documents that have these filenames", id: "findDocumentsByFilename", tag: "Uploads",
             returns: object({ documents: list(object({ filename: string, asset: ref(:Asset) })) }),
             takes: object({ filenames: list(string) }),
             about: "To ask, before uploading, whether a file is a new version of a document (check_in_asset_id) or a separate one. " \
                    "Case doesn't count. Photos, video and audio are never listed. At most 1000 filenames." do
      let(:body) { { filenames: [ a_document.filename ] } }
    end
  end

  path "/uploads/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_upload.id }
    endpoint :get, "Show an upload", id: "getUpload", tag: "Uploads", returns: ref(:Upload)
    delete "Cancel an upload" do
      tags "Uploads"
      operationId "deleteUpload"
      response "204", "No Content" do
        run_test!
      end
    end
  end

  path "/uploads/{id}/piece" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_upload.id }
    put "Send the next piece" do
      tags "Uploads"
      operationId "sendUploadPiece"
      description "The body is up to piece_size bytes of the file, starting at offset. 409 (code wrong_offset, " \
                  "with received_bytes) when offset isn't where the file has got to; 413 (code too_large)."
      consumes "application/octet-stream"
      produces "application/json"
      parameter name: :offset, in: :query, required: true, schema: integer
      parameter name: :piece, in: :body, required: true, schema: { type: :string, format: :binary }
      let(:offset) { 0 }
      let(:piece) { DamSpecHelpers::PNG }
      response "200", "OK" do
        schema ref(:Upload)
        run_test!
      end
    end
  end

  path "/uploads/{id}/checksum" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_upload.id }
    endpoint :post, "Finish an upload whose file the library already has", id: "checkUploadChecksum", tag: "Uploads", returns: ref(:Upload),
             takes: object({ checksum: string.merge(description: "Base64 MD5 of the whole file") }),
             about: "Worth asking when checksum_wanted is true. The upload is done, with duplicate and asset_id, when the library " \
                    "has the file; otherwise it is still receiving, and the file has to be sent." do
      let(:body) { { checksum: "1B2M2Y8AsgTpgAmY7PhCfg==" } }
    end
  end

  path "/uploads/{id}/part_url" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_upload.id }
    post "Get a signed link for one part (bucket destination)" do
      tags "Uploads"
      operationId "getUploadPartUrl"
      description "PUT the part's bytes to url before expires_at (15 minutes), and keep the ETag header the bucket answers " \
                  "with. Ask again for each retry. 409 (code wrong_destination) for uploads that go to the server."
      consumes "application/json"
      produces "application/json"
      parameter name: :body, in: :body, required: true, schema: object({ part_number: integer })
      let(:body) { { part_number: 1 } }
      response "409", "Conflict" do
        schema ref(:Error)
        run_test!
      end
    end
  end

  path "/uploads/{id}/finish" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { an_upload.tap { _1.pieces.append(StringIO.new(DamSpecHelpers::PNG), offset: 0) }.id }
    endpoint :post, "Finish an upload", id: "finishUpload", tag: "Uploads", status: 202, returns: ref(:Upload),
             takes: object({ parts: list(object({ part_number: integer, etag: string })) }, optional: [ :parts ]),
             about: "The asset is created in the background: poll GET /uploads/{id}. For the bucket destination, send every part " \
                    "with its ETag. 409 (code incomplete) while bytes or parts are missing." do
      let(:body) { {} }
    end
  end

  # --- Watched folders
  watched_folder_fields = object({ watched_folder: object(
    { name: string, path: string, scan_frequency_value: integer, scan_frequency_unit: string.merge(enum: %w[minutes hours days]),
      active: boolean, max_file_size_bytes: integer, auto_tags: string, network_drops: boolean,
      drop_access: string.merge(enum: %w[writers groups]), drop_group_ids: { type: :array, items: integer } }
  ).except(:required) })

  path "/watched_folders" do
    endpoint :get, "List watched folders", id: "listWatchedFolders", tag: "Watched folders", returns: list(ref(:WatchedFolder)) do
      before { a_watched_folder }
    end
    endpoint :post, "Create a watched folder", id: "createWatchedFolder", tag: "Watched folders", status: 201, returns: ref(:WatchedFolder), takes: watched_folder_fields do
      let(:body) do
        { watched_folder: { name: "New", path: Dir.tmpdir, scan_frequency_value: 5, scan_frequency_unit: "minutes", max_file_size_bytes: 10.megabytes } }
      end
    end
  end

  path "/watched_folders/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_watched_folder.id }
    endpoint :get, "Show a watched folder", id: "getWatchedFolder", tag: "Watched folders", returns: ref(:WatchedFolder)
    endpoint :patch, "Change a watched folder", id: "updateWatchedFolder", tag: "Watched folders", returns: ref(:WatchedFolder), takes: watched_folder_fields do
      let(:body) { { watched_folder: { name: "New" } } }
    end
    endpoint :delete, "Delete a watched folder", id: "deleteWatchedFolder", tag: "Watched folders", status: 204
  end

  path "/watched_folders/{id}/scan_now" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_watched_folder.id }
    endpoint :post, "Scan a watched folder now", id: "scanWatchedFolder", tag: "Watched folders", returns: ref(:Message)
  end

  path "/watched_folders/{id}/scan_history" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_watched_folder.id }
    endpoint :get, "List a watched folder's scans", id: "listWatchedFolderScans", tag: "Watched folders", returns: list(ref(:FolderScan)) do
      before { a_watched_folder.folder_scans.create!(tenant: tenant, started_at: 1.minute.ago, status: "completed", files_found: 2, files_processed: 2) }
    end
  end

  path "/watched_folders/{id}/notifications" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_watched_folder.id }
    endpoint :get, "List a watched folder's notifications", id: "listWatchedFolderNotifications", tag: "Watched folders",
             returns: object({ notifications: list(ref(:WatchedFolderNotification)), unread_count: integer }) do
      before { Dam::WatchFolderNotification.create_scan_completed(a_watched_folder, 2, 0) }
    end
  end

  path "/quarantined_drops" do
    endpoint :get, "List network drops that couldn't be imported", id: "listQuarantinedDrops", tag: "Watched folders",
             query: { watched_folder_id: integer }, returns: object({ items: list(ref(:QuarantinedDrop)) }),
             about: "The current user's own. With watched_folder_id, everyone's in that folder with dropped_by (admins and owners). " \
                    "kind is folder for a document that is a folder." do
      before { a_quarantined_drop }
    end
  end

  path "/quarantined_drops/{id}" do
    parameter name: :id, in: :path, schema: string
    let(:id) { a_quarantined_drop.id }
    endpoint :delete, "Delete a network drop that couldn't be imported", id: "deleteQuarantinedDrop", tag: "Watched folders", status: 204,
             query: { watched_folder_id: integer }
  end

  path "/duplicate_drops" do
    endpoint :get, "List network drops the library already had", id: "listDuplicateDrops", tag: "Watched folders",
             returns: object({ items: list(ref(:DuplicateDrop)), total: integer }),
             about: "The current user's own: the latest 100, and how many there are in all. name is the dropped file's; the asset has " \
                    "the same contents. Kept for 30 days or until cleared." do
      before { Dam::DuplicateDrop.remember!(user: user, asset: an_asset, name: "copy.png") }
    end
    endpoint :delete, "Clear network drops the library already had", id: "clearDuplicateDrops", tag: "Watched folders", status: 204,
             query: { "ids[]": list(integer) }, about: "Takes them off the list. Nothing is deleted from the library."
  end

  # --- Duplicates
  path "/duplicates" do
    before { create_asset(user) }
    totals = object({ groups: integer, copies: integer, bytes: integer, mergeable_groups: integer, mergeable_copies: integer, mergeable_bytes: integer })
    endpoint :get, "List files the library has more than once", id: "listDuplicates", tag: "Duplicates", query: { page: integer, per_page: integer },
             returns: object({ groups: list(ref(:DuplicateGroup)), totals: totals, page: integer, per_page: integer, total_pages: integer, retention_days: integer }),
             about: "Admins and owners. Assets with the same checksum and size, those that waste the most space first, up to 100 groups a page " \
                    "and the first 20 assets of each, the one to keep first. Image edits and the recycle bin aren't counted. copies and bytes " \
                    "count all but one asset of each group."
  end

  path "/duplicates/merge" do
    before { create_asset(user) }
    endpoint :post, "Merge duplicates", id: "mergeDuplicates", tag: "Duplicates",
             returns: object({ asset: ref(:Asset), groups: integer, copies: integer, bytes: integer, next: { type: :string, nullable: true },
                               skipped: list(object({ key: string, code: string })) }, optional: %i[asset groups next skipped]),
             takes: object({ key: string, all: { type: :boolean }, after: { type: :string, nullable: true } }, optional: %i[key all after]),
             about: "Admins and owners. With key, merges one group and answers with the asset that is kept, copies and bytes. With all: true, merges " \
                    "the next groups that can be merged and answers with groups, copies, bytes, skipped and next: repeat with after set to next " \
                    "until it is null. The kept asset gets the others' tags, collections, drop zones, faces and image edits; the others go to the " \
                    "recycle bin. 409 with code versions, checked_out or file_missing when a group can't be merged, 404 when it is gone." do
      let(:body) { { all: true } }
    end
  end

  # --- Faces
  person_fields = object({ name: string, thumbnail_asset_id: integer }, optional: [ :thumbnail_asset_id ])

  path "/face_people" do
    endpoint :get, "List people", id: "listFacePeople", tag: "Faces", query: { q: string, limit: integer }, returns: data(list(ref(:FacePerson))) do
      before { a_person }
    end
    endpoint :post, "Create a person", id: "createFacePerson", tag: "Faces", status: 201, returns: ref(:FacePerson), takes: person_fields do
      let(:body) { { name: "Eva" } }
    end
  end

  path "/face_people/{id}" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_person.id }
    endpoint :get, "Show a person", id: "getFacePerson", tag: "Faces", returns: ref(:FacePerson)
    endpoint :patch, "Change a person", id: "updateFacePerson", tag: "Faces", returns: ref(:FacePerson), takes: person_fields do
      let(:body) { { name: "Eva" } }
    end
    endpoint :delete, "Delete a person", id: "deleteFacePerson", tag: "Faces", status: 204
  end

  path "/face_detections/{id}/identify" do
    parameter name: :id, in: :path, schema: integer
    let(:id) { a_face.id }
    endpoint :put, "Say who a face is", id: "identifyFace", tag: "Faces", takes: object({ person_id: integer }),
             returns: object({ id: integer, person_id: integer, person_name: string }) do
      let(:body) { { person_id: a_person.id } }
    end
  end
end
