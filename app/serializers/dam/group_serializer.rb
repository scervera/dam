module Dam
  # JSON:API serializer for Dam::Group (/api/v1/groups). Pass include: [:members] to
  # embed the members as "included" user records (the groups page reads their email).
  class GroupSerializer
    include JSONAPI::Serializer

    set_type :group

    attributes :name, :description, :created_at, :updated_at, :owner_id

    attribute :member_count do |group|
      group.members.count
    end

    # Smart folders shared with the group: deleting it makes them private to their creators.
    attribute :smart_folder_count do |group|
      group.smart_folders.count
    end

    has_many :members, serializer: Dam::UserSerializer
  end
end
