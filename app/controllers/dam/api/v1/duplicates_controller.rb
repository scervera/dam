# Files the library has more than once (Dam::DuplicateFiles). Admins and owners only.
class Dam::Api::V1::DuplicatesController < Dam::Api::V1::BaseController
  MAX_PER_PAGE = 100
  # Of one group; count says how many there are.
  MAX_SHOWN = 20
  # How much "merge all" does in one request. Checking a file in a bucket takes a request of its own.
  BATCH = 20
  BATCH_TIME = 10.seconds

  before_action { authorize Dam::Asset.new(tenant: Dam.current_tenant), :merge_duplicates? }

  rescue_from(Dam::DuplicateFiles::Refused) do |refused|
    render json: { error: refused.message, code: refused.code }, status: refused.code == :not_found ? :not_found : :conflict
  end

  # GET /api/v1/duplicates?page=&per_page=
  def index
    page = [ params[:page].to_i, 1 ].max
    per_page = (params[:per_page].presence || 20).to_i.clamp(1, MAX_PER_PAGE)
    totals = Dam::DuplicateFiles.totals(tenant)
    render json: { groups: as_json_groups(Dam::DuplicateFiles.page(tenant, page: page, per_page: per_page)), totals: totals,
                   page: page, per_page: per_page, total_pages: totals[:groups].fdiv(per_page).ceil,
                   retention_days: Dam.config.asset_retention_days.call }
  end

  # POST /api/v1/duplicates/merge { key } merges one group. { all: true, after: } merges the next
  # ones that can be: repeat it with after set to next until next is null.
  def merge
    return merge_next if ActiveModel::Type::Boolean.new.cast(params[:all])

    merged = Dam::DuplicateFiles.merge(tenant, params.require(:key))
    render json: { asset: Dam::AssetSerializer.flat(merged.asset.reload), copies: merged.copies.size, bytes: merged.bytes }
  end

  private

  def tenant = Dam.current_tenant

  def merge_next
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + BATCH_TIME
    groups = Dam::DuplicateFiles.mergeable(tenant, after: params[:after], limit: BATCH)
    done = { groups: 0, copies: 0, bytes: 0 }
    skipped = []
    last = nil
    groups.each do |group|
      break if last && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      last = group.key
      merged = Dam::DuplicateFiles.merge(tenant, group.key)
      done[:groups] += 1
      done[:copies] += merged.copies.size
      done[:bytes] += merged.bytes
    rescue Dam::DuplicateFiles::Refused => e
      skipped << { key: group.key, code: e.code }
    end
    more = last && Dam::DuplicateFiles.mergeable(tenant, after: last, limit: 1).any?
    render json: { **done, skipped: skipped, next: (last if more) }
  end

  def as_json_groups(groups)
    shown = groups.to_h { |group| [ group.key, group.ids.first(MAX_SHOWN) ] }
    assets = policy_scope(tenant_scope(Dam::Asset)).where(id: shown.values.flatten)
                                                   .includes(:user, :tenant, :tags, :checked_out_by, file_attachment: :blob, thumbnail_attachment: :blob,
                                                                                                     preview_attachment: :blob).index_by(&:id)
    groups.map do |group|
      { key: group.key, byte_size: group.byte_size, count: group.count, extra_bytes: group.extra_bytes, blocked: group.blocked,
        keep_id: group.ids.first, assets: shown[group.key].filter_map { |id| assets[id] && Dam::AssetSerializer.flat(assets[id]) } }
    end
  end
end
