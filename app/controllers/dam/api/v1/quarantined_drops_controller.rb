# Network drops that couldn't be imported (Dam::DropQuarantine): the current user's own, or with
# watched_folder_id everyone's in that folder, for those who manage watched folders.
class Dam::Api::V1::QuarantinedDropsController < Dam::Api::V1::BaseController
  before_action :set_items

  # GET /api/v1/quarantined_drops
  def index
    items = @items.filter_map do |item|
      @folder ? item.as_json.merge(dropped_by: uploader(item.user_id)) : item.as_json
    rescue Errno::ENOENT # Taken out meanwhile.
      nil
    end
    render json: { items: items }
  end

  # DELETE /api/v1/quarantined_drops/:id
  def destroy
    item = @items.find { |candidate| candidate.id == params[:id] }
    return render_error("It isn't there any more.", :not_found) unless item

    item.delete!
    Dam::DropQuarantine.new(item.folder).tidy
    head :no_content
  end

  private

  def set_items
    if params[:watched_folder_id].blank?
      @items = Dam::DropQuarantine.items_of(current_user, tenant: Dam.current_tenant)
    elsif current_user.admin? || current_user.tenant_owner?
      @folder = tenant_scope(Dam::WatchedFolder).find(params[:watched_folder_id])
      @items = Dam::DropQuarantine.new(@folder).items
    else
      render_error("Forbidden", :forbidden)
    end
  end

  # Null when the account is gone.
  def uploader(user_id)
    @uploaders ||= {}
    @uploaders[user_id] ||= Dam.user_class_name.constantize.find_by(id: user_id)&.then { |user| Dam.config.serialize_user.call(user) }
  end
end
