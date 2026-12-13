require "rails_helper"

RSpec.describe "Groups" do
  let(:tenant) { create_tenant }
  let(:admin) { create_user(tenant, role: "admin") }
  let(:writer) { create_user(tenant) }

  def smart_folder(name, **attrs)
    Dam::SmartFolder.create!(name: name, tag_criteria: "trip", user: writer, tenant: tenant, match_logic: "any",
                             sort_order: 0, visibility_level: "personal", **attrs)
  end

  describe "GET /groups" do
    it "lists every group in the tenant, without an active attribute" do
      Dam::Group.create!(name: "Media", owner: admin, tenant: tenant)
      Dam::Group.create!(name: "Design", owner: writer, tenant: tenant)
      Dam::Group.create!(name: "Theirs", owner: create_user(create_tenant("Other")), tenant: Tenant.last)

      get "/api/v1/groups", headers: auth(writer)

      expect(response).to have_http_status(:ok)
      groups = response.parsed_body["data"]
      expect(groups.map { _1.dig("attributes", "name") }).to eq(%w[Design Media])
      expect(groups.first["attributes"]).not_to have_key("active")
      expect(groups.first["attributes"]).to include("smart_folder_count" => 0)
    end
  end

  describe "DELETE /groups/:id" do
    it "makes the group's smart folders private to their creators and counts them" do
      group = Dam::Group.create!(name: "Media", owner: admin, tenant: tenant)
      group.add_member(writer)
      shared = smart_folder("Shared", visibility_level: "group", group: group, shared_user_ids: [ admin.id ].to_json)
      also = smart_folder("Also", visibility_level: "group", group: group)
      untouched = smart_folder("Global", visibility_level: "global")

      get "/api/v1/groups/#{group.id}", headers: auth(admin)
      expect(response.parsed_body.dig("data", "attributes", "smart_folder_count")).to eq(2)

      delete "/api/v1/groups/#{group.id}", headers: auth(admin)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("unshared_smart_folders" => 2)
      expect(Dam::Group.exists?(group.id)).to be(false)
      expect(Dam::GroupMembership.where(group_id: group.id)).to be_empty
      expect(shared.reload).to have_attributes(visibility_level: "personal", group_id: nil, shared_user_ids: [ admin.id ].to_json)
      expect(also.reload).to have_attributes(visibility_level: "personal", group_id: nil)
      expect(untouched.reload.visibility_level).to eq("global")
    end

    it "is admin only" do
      group = Dam::Group.create!(name: "Media", owner: admin, tenant: tenant)

      delete "/api/v1/groups/#{group.id}", headers: auth(writer)

      expect(response).to have_http_status(:forbidden)
      expect(Dam::Group.exists?(group.id)).to be(true)
    end
  end

  describe "names" do
    it "are unique per tenant regardless of case and owner" do
      Dam::Group.create!(name: "Design", owner: writer, tenant: tenant)

      post "/api/v1/groups", params: { group: { name: " design " } }, headers: auth(admin)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq("Name has already been taken")
      expect(Dam::Group.new(name: "Design", owner: admin, tenant: create_tenant("Other"))).to be_valid
    end

    it "ignore an active parameter" do
      post "/api/v1/groups", params: { group: { name: "Media", active: false } }, headers: auth(admin)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.dig("data", "attributes")).not_to have_key("active")
    end

    it "clashing within a tenant are renamed, oldest first" do
      ActiveRecord::Base.connection.remove_index :dam_groups, name: "index_dam_groups_on_tenant_id_and_lower_name"
      make = ->(name, t = tenant) { Dam::Group.new(name: name, owner: admin, tenant: t).tap { _1.save!(validate: false) } }
      first, second, third = make["Design"], make["design"], make["DESIGN"]
      taken = make["design (2)"]
      other = make["Design", create_tenant("Other")]

      expect(Dam::Group.rename_duplicate_names!).to eq(2)

      expect([ first, second, third, taken, other ].map { _1.reload.name })
        .to eq([ "Design", "design (3)", "DESIGN (4)", "design (2)", "Design" ])
    end
  end
end
