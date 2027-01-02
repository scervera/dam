# The current user's network drops that the library already had (Dam::DuplicateDrop).
class Dam::Api::V1::DuplicateDropsController < Dam::Api::V1::BaseController
  LIMIT = 100

  # GET /api/v1/duplicate_drops: the latest ones, and how many there are in all.
  def index
    drops = own.current
    render json: { items: drops.includes(:asset).order(dropped_at: :desc, id: :desc).limit(LIMIT).map(&:as_api_json), total: drops.count }
  end

  # DELETE /api/v1/duplicate_drops?ids[]=1: takes them off the list. Named one by one, so a drop
  # that arrived after the list was read isn't cleared unseen.
  def destroy
    own.where(id: params[:ids]).delete_all
    head :no_content
  end

  private

  def own = tenant_scope(Dam::DuplicateDrop).where(user: current_user)
end
