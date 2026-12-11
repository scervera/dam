module Dam
  class Engine < ::Rails::Engine
    isolate_namespace Dam

    # The engine ships no migrations to run in place: new apps get the tables from
    # `bin/rails generate dam:install`. Apps that already have them keep their own.
    config.paths["db/migrate"] = []

    # Keep stream tokens (GET /assets/:id/stream?st=) out of the app's logs.
    initializer "dam.filter_parameters" do |app|
      app.config.filter_parameters += [ /\Ast\z/ ]
    end
  end
end
