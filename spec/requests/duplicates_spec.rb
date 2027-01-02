require "rails_helper"

RSpec.describe "Duplicates already in the library" do
  let(:tenant) { create_tenant }
  let(:owner) { create_user(tenant, role: "owner") }
  let(:admin) { create_user(tenant, role: "admin") }
  let(:writer) { create_user(tenant) }
  let(:png) { DamSpecHelpers::PNG }

  before { allow(Dam.config).to receive(:soft_delete_enabled).and_return(-> { true }) }

  def json = response.parsed_body

  # Saved directly, as assets were before the library kept one copy of each file.
  def add(body = png, name: "photo.png", type: "image/png", user: writer, **attrs)
    Dam.current_tenant = user.tenant
    asset = Dam::Asset.new(name: name, tenant: user.tenant, user: user, **attrs)
    asset.file.attach(io: StringIO.new(body), filename: name, content_type: type)
    asset.save!
    Dam::Asset.find(asset.id)
  end

  def pdf(body = DesignFiles.pdf, **attrs) = add(body, name: "Brochure.pdf", type: "application/pdf", **attrs)

  def api(verb, path, user = owner, **params) = public_send(verb, "/api/v1#{path}", params: params.presence, headers: auth(user), as: :json)

  def list(**params)
    get "/api/v1/duplicates", params: params, headers: auth(owner)
    json["groups"]
  end

  def merge(asset, user = owner) = api(:post, "/duplicates/merge", user, key: Dam::DuplicateFiles.key_for(asset.file_byte_size, asset.file_checksum))

  def in_library = Dam::Asset.not_deleted.order(:id).ids

  describe "the list" do
    it "groups identical files whatever their names, those that waste the most first" do
      small = [ add, add(name: "copy.png") ]
      large = [ add("#{png}#{"x" * 500}"), add("#{png}#{"x" * 500}") ]
      add("#{png}y")

      groups = list
      expect(groups.map { |group| group["assets"].pluck("id") }).to eq([ large.map(&:id), small.map(&:id) ])
      expect(groups.last).to include("count" => 2, "byte_size" => png.bytesize, "extra_bytes" => png.bytesize, "keep_id" => small.first.id, "blocked" => nil)
      expect(json["totals"]).to include("groups" => 2, "copies" => 2, "bytes" => (png.bytesize * 2) + 500, "mergeable_groups" => 2)
    end

    it "leaves out the recycle bin, image edits and other libraries" do
      original = add
      add(parent_asset: original, lineage_id: original.id.to_s, derivative_kind: "edit")
      add.soft_delete!
      add(user: create_user(create_tenant("Other")))

      expect(list).to eq([])
      expect(json["totals"]).to include("groups" => 0, "copies" => 0, "bytes" => 0)
    end

    it "comes in pages" do
      3.times { |n| 2.times { add("#{png}#{"x" * n}") } }
      expect(list(per_page: 2).size).to eq(2)
      expect(json["total_pages"]).to eq(2)
      expect(list(per_page: 2, page: 2).size).to eq(1)
    end

    it "is for admins and owners" do
      add
      copy = add
      api(:get, "/duplicates", admin)
      expect(response).to have_http_status(:ok)
      api(:get, "/duplicates", writer)
      expect(response).to have_http_status(:forbidden)
      merge(copy, writer)
      expect(response).to have_http_status(:forbidden)
      expect(in_library.size).to eq(2)
    end
  end

  describe "merging" do
    it "keeps the oldest and puts the others in the recycle bin" do
      first = add
      others = [ add, add ]

      expect { merge(others.last) }.to have_enqueued_job(Dam::PurgeAssetJob).exactly(:twice)
      expect(response).to have_http_status(:ok)
      expect(json).to include("copies" => 2, "bytes" => png.bytesize * 2)
      expect(json["asset"]["id"]).to eq(first.id)
      expect(in_library).to eq([ first.id ])
      expect(others.map { |asset| asset.reload.purge_after }).to all(be_future)
      expect(list).to eq([])
    end

    it "combines tags, collections and the description, and copies keep theirs" do
      kept = add
      copy = add(description: "Our logo")
      kept.add_tag("Logo")
      copy.add_tag("logo")
      copy.add_tag("Blue")
      collection = Dam::Collection.create!(name: "Brand", tenant: tenant, user: writer, is_public: true)
      both = Dam::Collection.create!(name: "Both", tenant: tenant, user: writer, is_public: true)
      [ [ collection, copy ], [ both, kept ], [ both, copy ] ].each { |target, asset| target.add_asset(asset) }

      merge(kept)
      expect(kept.reload.tag_names).to contain_exactly("Logo", "Blue")
      expect(kept.description).to eq("Our logo")
      expect(kept.collection_assets.pluck(:collection_id)).to contain_exactly(collection.id, both.id)

      api(:post, "/assets/#{copy.id}/restore")
      expect(copy.reload.tag_names).to contain_exactly("Logo", "Blue")
    end

    it "moves drop zone files, and doesn't list an asset twice in a zone" do
      kept = add
      copy = add
      shared, other = %w[Shared Other].map { |name| Dam::DropZone.create!(name: name, tenant: tenant, owner: owner) }
      shared.take!(kept, uploaded_by: writer, filename: "a.png", file_size: 1)
      [ shared, other ].each { |zone| zone.take!(copy, uploaded_by: writer, filename: "b.png", file_size: 1) }

      merge(kept)
      expect(kept.drop_zone_files.pluck(:drop_zone_id)).to contain_exactly(shared.id, other.id)
      expect([ shared, other ].map(&:file_count)).to eq([ 1, 1 ])
    end

    it "moves image edits, and edits of those, to the asset that is kept" do
      kept = add
      copy = add
      edit = add("#{png}edit", parent_asset: copy, lineage_id: copy.id.to_s, derivative_kind: "edit")
      second = add("#{png}second", parent_asset: edit, lineage_id: copy.id.to_s, derivative_kind: "edit")

      merge(kept)
      expect(edit.reload.parent_asset_id).to eq(kept.id)
      expect(second.reload.parent_asset_id).to eq(edit.id)
      expect([ edit, second ].map(&:lineage_id)).to all(eq(kept.id.to_s))
      expect(in_library).to eq([ kept, edit, second ].map(&:id))
    end

    def face(asset, left, person = nil)
      Dam::FaceDetection.create!(asset: asset, tenant: tenant, person: person, bounding_box: { x: left, y: 0.2, width: 0.1, height: 0.1 })
    end

    it "moves faces to an asset without any, and people's pictures" do
      kept = add
      copy = add
      eva = Dam::FacePerson.create!(name: "Eva", tenant: tenant, thumbnail_asset: copy)
      moved = face(copy, 0.1, eva)

      merge(kept)
      expect(kept.face_detections.ids).to eq([ moved.id ])
      expect(eva.reload).to have_attributes(thumbnail_asset_id: kept.id, face_count: 1)
    end

    it "only takes over names when the kept asset has the same faces" do
      kept = add
      copy = add
      eva, tom = %w[Eva Tom].map { |name| Dam::FacePerson.create!(name: name, tenant: tenant) }
      unnamed = face(kept, 0.1)
      named = face(kept, 0.5, tom)
      unknown = face(kept, 0.8)
      [ [ 0.101, eva ], [ 0.5, eva ], [ 0.3, eva ] ].each { |left, person| face(copy, left, person) }

      merge(kept)
      expect([ unnamed, named, unknown ].map { |mine| mine.reload.person }).to eq([ eva, tom, nil ])
      expect(kept.face_detections.count).to eq(3)
    end

    it "moves notices about dropped duplicates" do
      kept = add
      copy = add
      Dam::DuplicateDrop.remember!(user: writer, asset: kept, name: "a.png")
      Dam::DuplicateDrop.remember!(user: writer, asset: copy, name: "a.png")
      Dam::DuplicateDrop.remember!(user: writer, asset: copy, name: "b.png")

      merge(kept)
      expect(Dam::DuplicateDrop.pluck(:asset_id, :name)).to contain_exactly([ kept.id, "a.png" ], [ kept.id, "b.png" ])
    end

    it "lets the host move its own references, and undoes everything when that fails" do
      kept = add
      copy = add
      copy.add_tag("Blue")
      seen = []
      listener = ActiveSupport::Notifications.subscribe("asset_merging.dam") do |event|
        seen << event.payload.values_at(:asset, :into).map(&:id)
        raise "no" if seen.size == 1
      end

      expect { Dam::DuplicateFiles.merge(tenant, Dam::DuplicateFiles.key_for(kept.file_byte_size, kept.file_checksum)) }.to raise_error(StandardError)
      expect(in_library).to eq([ kept.id, copy.id ])
      expect(kept.reload.tag_names).to eq([])

      merge(kept)
      expect(seen.last).to eq([ copy.id, kept.id ])
      expect(in_library).to eq([ kept.id ])
    ensure
      ActiveSupport::Notifications.unsubscribe(listener)
    end

    it "announces the kept asset as changed and the others as deleted" do
      kept = add
      copy = add
      seen = []
      listener = ActiveSupport::Notifications.subscribe(/\Aasset_(updated|deleted)\.dam\z/) { |event| seen << [ event.name, event.payload[:asset].id ] }
      merge(kept)
      expect(seen).to include([ "asset_updated.dam", kept.id ], [ "asset_deleted.dam", copy.id ])
    ensure
      ActiveSupport::Notifications.unsubscribe(listener)
    end

    it "keeps an older copy's place for one whose file is in storage" do
      lost = add
      good = add
      lost.file.blob.service.delete(lost.file.blob.key)

      merge(good)
      expect(json["asset"]["id"]).to eq(good.id)
      expect(in_library).to eq([ good.id ])
    end

    it "refuses when no copy's file is in storage" do
      assets = [ add, add ]
      assets.each { |asset| asset.file.blob.service.delete(asset.file.blob.key) }

      merge(assets.first)
      expect(response).to have_http_status(:conflict)
      expect(json["code"]).to eq("file_missing")
      expect(in_library.size).to eq(2)
    end

    it "says so when they aren't duplicates any more" do
      merge(add)
      expect(response).to have_http_status(:not_found)
      api(:post, "/duplicates/merge", owner, key: "nonsense")
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "documents" do
    def new_version(asset, body)
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(body), filename: "Brochure.pdf", content_type: "application/pdf")
      Dam::DocumentVersions.check_in(asset, blob, user: writer, filename: "Brochure.pdf")
    end

    let(:second) { "#{DesignFiles.pdf}% second\n" }

    it "keeps the one with a version history" do
      plain = pdf(second)
      document = pdf
      new_version(document, second)

      expect(list.first).to include("keep_id" => document.id, "blocked" => nil)
      merge(plain)
      expect(in_library).to eq([ document.id ])
      expect(document.reload.versions.count).to eq(2)
    end

    it "leaves a group alone when several have a history" do
      documents = [ pdf, pdf ]
      documents.each { |document| new_version(document, second) }

      expect(list.first["blocked"]).to eq("versions")
      expect(json["totals"]).to include("groups" => 1, "mergeable_groups" => 0, "mergeable_bytes" => 0)
      merge(documents.first.reload)
      expect(response).to have_http_status(:conflict)
      expect(json["code"]).to eq("versions")
      expect(in_library.size).to eq(2)
    end

    it "leaves a group alone when one that would go is checked out, but not when the kept one is" do
      kept, copy = pdf, pdf
      Dam::DocumentVersions.check_out(copy, writer)
      expect(list.first["blocked"]).to eq("checked_out")
      merge(kept)
      expect(json["code"]).to eq("checked_out")

      Dam::DocumentVersions.release(copy)
      Dam::DocumentVersions.check_out(kept, writer)
      expect(list.first["blocked"]).to be_nil
      merge(kept)
      expect(in_library).to eq([ kept.id ])
      expect(kept.reload).to be_checked_out_by(writer)
    end
  end

  describe "merging all" do
    def merge_all
      answers = []
      after = nil
      loop do
        api(:post, "/duplicates/merge", owner, all: true, after: after)
        answers << json
        after = json["next"]
        break answers if after.nil?
      end
    end

    it "goes through all groups that can be merged, a few at a time" do
      stub_const("Dam::Api::V1::DuplicatesController::BATCH", 2)
      kept = Array.new(3) { |n| Array.new(2) { add("#{png}#{"x" * n}") }.first }
      checked_out = Array.new(2) { pdf }
      Dam::DocumentVersions.check_out(checked_out.last, writer)

      answers = merge_all
      expect(answers.pluck("groups")).to eq([ 2, 1 ])
      expect(in_library).to eq([ *kept, *checked_out ].map(&:id))
    end

    it "goes on after a group it can't merge" do
      lost = Array.new(2) { add }
      lost.each { |asset| asset.file.blob.service.delete(asset.file.blob.key) }
      kept = Array.new(2) { add("#{png}x") }.first

      expect(merge_all.flat_map { |answer| answer["skipped"].pluck("code") }).to eq([ "file_missing" ])
      expect(in_library).to eq([ *lost, kept ].map(&:id))
    end

    it "does nothing without duplicates" do
      add
      expect(merge_all).to eq([ { "groups" => 0, "copies" => 0, "bytes" => 0, "skipped" => [], "next" => nil } ])
    end
  end

  it "keeps one asset when a group is merged twice" do
    kept = add
    add
    key = Dam::DuplicateFiles.key_for(kept.file_byte_size, kept.file_checksum)
    Dam::DuplicateFiles.merge(tenant, key)
    expect { Dam::DuplicateFiles.merge(tenant, key) }.to raise_error(Dam::DuplicateFiles::Refused)
    expect(in_library).to eq([ kept.id ])
  end
end
