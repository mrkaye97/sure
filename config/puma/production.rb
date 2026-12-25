# Runs Sure's background jobs inside the web process, so the app is loaded into
# memory once instead of twice. In production Puma reads this file instead of
# config/puma.rb.
require "erb"
require "yaml"

instance_eval(File.read("config/puma.rb"), "config/puma.rb")

# RAILS_MAX_THREADS is also the database connection limit, which now has to cover
# the web threads and the job threads together, so the web threads are set here.
threads 3, 3

sidekiq = nil

after_booted do
  settings = YAML.safe_load(ERB.new(File.read("config/sidekiq.yml")).result, permitted_classes: [ Symbol ])

  sidekiq = Sidekiq.configure_embed do |config|
    config.concurrency = 2
    config.queues = settings.fetch("queues")
    settings.fetch("capsules", {}).each do |name, options|
      config.capsule(name) do |capsule|
        capsule.concurrency = options.fetch("concurrency")
        capsule.queues = options.fetch("queues")
      end
    end
  end
  sidekiq.run
end

# Puma calls this from its SIGTERM handler, where Ruby can't take the locks
# Sidekiq needs to return unfinished jobs to the queue. A new thread can.
after_stopped { Thread.new { sidekiq&.stop }.join }
