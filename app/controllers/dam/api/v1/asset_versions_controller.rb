module Dam
  module Api
    module V1
      # Check-out and the version history of documents and design files (Dam::DocumentVersions):
      #
      #   POST   assets/:id/check_out                  -> the asset, checked out by you; then download it as usual
      #   POST   assets/:id/release                    -> the asset, checked out by nobody
      #   GET    assets/:id/versions                   -> { versions: [...] }, newest first
      #   POST   assets/:id/versions/:number/restore   -> the asset, with that version's file as a new version
      #   DELETE assets/:id/versions/:number           -> deletes an older version for good (admins and owners)
      #
      # Checking in is an upload: POST uploads with check_in_asset_id. Older versions are downloaded
      # with ?version= on assets/:id/stream and stream_url. Errors are { error, code, ... }.
      class AssetVersionsController < BaseController
        before_action :load_asset

        rescue_from(Dam::DocumentVersions::Refused) do |refused|
          render json: { error: refused.message, code: refused.code, **refused.extra }, status: self.class.status_for(refused)
        end

        # 409 for what may be possible later, 422 for what never is.
        def self.status_for(refused)
          refused.code.in?(%i[checked_out newer_version]) ? :conflict : :unprocessable_content
        end

        def index
          authorize @asset, :show?
          render_success(versions: Dam::DocumentVersions.history(@asset).map(&:as_api_json))
        end

        def check_out
          authorize @asset, :check_out?
          Dam::DocumentVersions.check_out(@asset, current_user)
          render_asset
        end

        def release
          authorize @asset, :release?
          Dam::DocumentVersions.release(@asset)
          render_asset
        end

        def restore
          authorize @asset, :check_in?
          Dam::DocumentVersions.restore(@asset, params[:number], user: current_user)
          render_asset
        rescue ActiveRecord::RecordNotFound
          render_error("Version not found", :not_found)
        end

        def destroy
          authorize @asset, :delete_version?
          Dam::DocumentVersions.delete(@asset, params[:number])
          head :no_content
        rescue ActiveRecord::RecordNotFound
          render_error("Version not found", :not_found)
        end

        private

        def load_asset
          @asset = policy_scope(Dam::Asset.where(tenant: Dam.current_tenant)).find(params[:asset_id] || params[:id])
        rescue ActiveRecord::RecordNotFound
          render_error("Asset not found", :not_found)
        end

        def render_asset = render_success(Dam::AssetSerializer.flat(@asset.reload))
      end
    end
  end
end
