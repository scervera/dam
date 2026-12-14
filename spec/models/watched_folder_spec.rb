require "rails_helper"

RSpec.describe Dam::WatchedFolder do
  let(:tenant) { create_tenant }

  def make_folder(name: "Inbox", **attrs)
    described_class.create!(tenant: tenant, name: name, path: Dir.mktmpdir, scan_frequency_value: 5,
                            scan_frequency_unit: "minutes", max_file_size_bytes: 10.megabytes, **attrs)
  end

  describe "dav_slug" do
    it "is made from the name, unique per tenant, and kept on rename" do
      first = make_folder(name: "Studio Inbox!")
      second = make_folder(name: "Studio inbox")
      third = make_folder(name: "Studio inbox")

      expect([ first.dav_slug, second.dav_slug, third.dav_slug ]).to eq(%w[studio-inbox studio-inbox-2 studio-inbox-3])

      first.update!(name: "Renamed")
      expect(first.reload.dav_slug).to eq("studio-inbox")
    end

    it "can't be changed once set" do
      folder = make_folder
      expect(folder.update(dav_slug: "other")).to be(false)
      expect(folder.errors[:dav_slug]).to be_present
    end

    it "falls back to 'folder' for names with nothing to keep" do
      expect(make_folder(name: "★★★").dav_slug).to eq("folder")
    end

    it "is assigned to folders that predate it" do
      folder = make_folder(name: "Old")
      folder.update_column(:dav_slug, nil)

      described_class.assign_missing_dav_slugs!

      expect(folder.reload.dav_slug).to eq("old")
    end
  end

  describe "network drops" do
    let(:drop_root) { Dir.mktmpdir }

    before { allow(Dam.config).to receive(:drop_root).and_return(drop_root) }
    after { FileUtils.rm_rf(drop_root) }

    it "are off by default" do
      folder = make_folder
      expect(folder).to have_attributes(network_drops: false, drop_access: "writers", drop_group_ids: [])
      expect(folder.drop_allowed?(create_user(tenant))).to be(false)
      expect(folder.dav_url).to be_nil
    end

    it "can't be turned on without a drop root" do
      allow(Dam.config).to receive(:drop_root).and_return(nil)
      folder = make_folder
      expect(folder.update(network_drops: true)).to be(false)
      expect(folder.errors.full_messages).to include("Network drops aren't set up on this server.")
    end

    it "can't be turned on while the host says they're unavailable" do
      allow(Dam.config).to receive(:network_drops_unavailable_reason).and_return(->(_t) { "Network drops need HTTPS." })
      folder = make_folder
      expect(folder.update(network_drops: true)).to be(false)
      expect(folder.errors.full_messages).to eq([ "Network drops need HTTPS." ])
    end

    it "lets every writer drop with drop_access writers, never viewers or disabled users" do
      folder = make_folder(network_drops: true)
      writer = create_user(tenant)
      disabled = create_user(tenant).tap { |u| u.update!(disabled_at: Time.current) }

      expect(folder.drop_allowed?(writer)).to be(true)
      expect(folder.drop_allowed?(create_user(tenant, role: "viewer"))).to be(false)
      expect(folder.drop_allowed?(disabled)).to be(false)
      expect(folder.drop_allowed?(create_user(create_tenant("Other")))).to be(false)
    end

    it "is refused when the folder is inactive" do
      folder = make_folder(network_drops: true, active: false)
      expect(folder.drop_allowed?(create_user(tenant))).to be(false)
    end

    it "lets only members of drop_group_ids drop with drop_access groups" do
      owner = create_user(tenant, role: "owner")
      group = Dam::Group.create!(tenant: tenant, owner: owner, name: "Photographers")
      member = create_user(tenant)
      group.add_member(member)
      viewer_member = create_user(tenant, role: "viewer")
      group.add_member(viewer_member)

      folder = make_folder(network_drops: true, drop_access: "groups", drop_group_ids: [ group.id.to_s ])

      expect(folder.drop_group_ids).to eq([ group.id ])
      expect(folder.drop_allowed?(member)).to be(true)
      expect(folder.drop_allowed?(create_user(tenant))).to be(false)
      expect(folder.drop_allowed?(viewer_member)).to be(false)
    end

    it "needs at least one group, from this tenant, with drop_access groups" do
      other_owner = create_user(create_tenant("Other"), role: "owner")
      foreign = Dam::Group.create!(tenant: other_owner.tenant, owner: other_owner, name: "Theirs")

      folder = make_folder
      expect(folder.update(network_drops: true, drop_access: "groups")).to be(false)
      expect(folder.errors[:drop_group_ids]).to include("must include at least one group")
      expect(folder.update(network_drops: true, drop_access: "groups", drop_group_ids: [ foreign.id ])).to be(false)
      expect(folder.errors[:drop_group_ids]).to include("must be groups in this organization")
    end

    it "keeps saving after one of its groups is deleted" do
      owner = create_user(tenant, role: "owner")
      group = Dam::Group.create!(tenant: tenant, owner: owner, name: "Temp")
      folder = make_folder(network_drops: true, drop_access: "groups", drop_group_ids: [ group.id ])
      group.destroy!

      expect { folder.update!(total_files_found: 3) }.not_to raise_error
    end

    it "puts each user's drops in their own directory and gives the host's URL" do
      allow(Dam.config).to receive(:dav_url_for).and_return(->(f) { "https://dam.example/dav/#{f.dav_slug}/" })
      folder = make_folder(network_drops: true)
      user = create_user(tenant)

      expect(folder.drop_dir).to eq(File.join(drop_root, folder.id.to_s))
      expect(folder.drop_dir_for(user)).to eq(File.join(drop_root, folder.id.to_s, user.id.to_s))
      expect(folder.dav_url).to eq("https://dam.example/dav/inbox/")
    end
  end
end
