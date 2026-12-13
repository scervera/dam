namespace :dam do
  namespace :derivatives do
    desc "Remake the thumbnails and previews of transparent images (enqueues one job per candidate)"
    task transparent: :environment do
      ids = Dam::TransparentDerivativesJob.candidate_ids
      ids.each { |id| Dam::TransparentDerivativesJob.perform_later(id) }
      puts "Enqueued #{ids.size} image(s) to check for transparency."
    end
  end
end
