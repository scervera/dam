module Dam
  # Adds the host's extra attributes (Dam.config.asset_serializer_extensions) to the flat
  # asset representations. Include after FlatSerialization.
  module AssetExtensions
    extend ActiveSupport::Concern

    class_methods do
      def flat(resource, **options)
        result = super
        return result if result.nil? || Dam.config.asset_serializer_extensions.empty?
        return extend_asset(result, resource) unless result.is_a?(Array)

        result.zip(resource.to_a).map { |attributes, asset| extend_asset(attributes, asset) }
      end

      private

      def extend_asset(attributes, asset)
        Dam.config.asset_serializer_extensions.reduce(attributes) do |result, extension|
          result.merge(extension.call(asset).to_h.symbolize_keys)
        end
      end
    end
  end
end
