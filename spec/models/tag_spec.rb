require "rails_helper"

RSpec.describe Dam::Tag do
  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }

  # Tags that differ only by case, as databases from before 0.6.0 can hold.
  def without_case_insensitive_index
    ActiveRecord::Base.connection.remove_index :dam_tags, name: "index_dam_tags_on_tenant_id_and_lower_name"
    yield
  end

  def legacy_tag(name, tenant: self.tenant)
    tag = Dam::Tag.new(name: name, tenant: tenant)
    tag.save!(validate: false)
    tag
  end

  def tag_asset(asset, tag) = Dam::AssetTag.create!(asset: asset, tag: tag, tenant: tenant)

  it "treats names that differ only by case as the same name" do
    Dam::Tag.create!(name: "Beach", tenant: tenant)

    duplicate = Dam::Tag.new(name: "beach", tenant: tenant)
    expect(duplicate).not_to be_valid
    expect { duplicate.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(Dam::Tag.new(name: "beach", tenant: create_tenant("Other"))).to be_valid
  end

  describe ".find_or_create_named" do
    it "reuses the tenant's tag in any case and spacing" do
      beach = Dam::Tag.create!(name: "Beach", tenant: tenant)

      expect(Dam::Tag.find_or_create_named("beach", tenant: tenant)).to eq(beach)
      expect(Dam::Tag.find_or_create_named("  BEACH ", tenant: tenant)).to eq(beach)
      expect(Dam::Tag.where(tenant: tenant).count).to eq(1)
    end

    it "creates a new tag spelled as given" do
      tag = Dam::Tag.find_or_create_named(" Summer Trip ", tenant: tenant)

      expect(tag).to be_persisted
      expect(tag.name).to eq("Summer Trip")
    end

    it "returns an unsaved tag for an invalid name" do
      expect(Dam::Tag.find_or_create_named("x", tenant: tenant)).not_to be_persisted
    end
  end

  describe ".merge_case_duplicates!" do
    it "moves assets to the tag on the most assets, touches them and fixes smart folders" do
      without_case_insensitive_index do
        a, b, c = create_asset(user, name: "a.png"), create_asset(user, name: "b.png"), create_asset(user, name: "c.png")
        upper = legacy_tag("Beach")
        lower = legacy_tag("beach")
        shouty = legacy_tag("BEACH")
        tag_asset(a, upper)
        tag_asset(b, upper)
        tag_asset(b, lower)
        tag_asset(c, lower)
        tag_asset(c, shouty)
        folder = Dam::SmartFolder.create!(name: "Sea", tag_criteria: "beach, BEACH, sunset", user: user, tenant: tenant,
                                          visibility_level: "global", match_logic: "any", sort_order: 0)
        other_tenant_tag = legacy_tag("beach", tenant: create_tenant("Other"))
        Dam::Asset.where(id: [ a, b, c ]).update_all(updated_at: 1.day.ago)

        expect(Dam::Tag.merge_case_duplicates!).to eq(2)

        expect(Dam::Tag.where(tenant: tenant).pluck(:name)).to eq([ "Beach" ])
        expect(upper.reload.assets).to contain_exactly(a, b, c)
        expect(Dam::AssetTag.where(tag: upper).count).to eq(3)
        expect(Dam::Asset.where(id: [ b, c ]).pluck(:updated_at)).to all(be > 1.minute.ago)
        expect(folder.reload.tag_names).to eq([ "Beach", "sunset" ])
        expect(other_tenant_tag.reload.name).to eq("beach")
      end
    end
  end

  describe "smart folders" do
    let(:folder_attrs) { { user: user, tenant: tenant, visibility_level: "global", sort_order: 0 } }

    it "match tag names in any case, for any and all" do
      both, beach_only = create_asset(user, name: "both.png"), create_asset(user, name: "beach.png")
      both.add_tag("Beach")
      both.add_tag("sunset")
      beach_only.add_tag("beach")

      any = Dam::SmartFolder.create!(name: "Any", tag_criteria: "BEACH", match_logic: "any", **folder_attrs)
      all = Dam::SmartFolder.create!(name: "All", tag_criteria: "beach, Sunset", match_logic: "all", **folder_attrs)

      expect(any.assets).to contain_exactly(both, beach_only)
      expect(any.asset_count).to eq(2)
      expect(all.assets).to contain_exactly(both)
      expect(all.asset_count).to eq(1)
      expect(any.matches_asset?(beach_only)).to be(true)
      expect(all.matches_asset?(both)).to be(true)
      expect(all.matches_asset?(beach_only)).to be(false)
    end
  end
end
