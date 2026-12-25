defmodule SureWeb.SessionHTML do
  use SureWeb, :html

  def new(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-lg font-semibold">Sure</h1>
      <p :if={@error} role="alert" class="mb-3 text-negative">{@error}</p>
      <form action={~p"/sign-in"} method="post" class="space-y-3">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <label class="block">
          <span class="text-muted">Email</span>
          <input
            type="email"
            name="email"
            value={@email}
            required
            autofocus
            autocomplete="username"
            class="field w-full"
          />
        </label>
        <label class="block">
          <span class="text-muted">Password</span>
          <input
            type="password"
            name="password"
            required
            autocomplete="current-password"
            class="field w-full"
          />
        </label>
        <button class="w-full rounded bg-text px-3 py-1.5 font-medium text-surface">Sign in</button>
      </form>
    </main>
    """
  end
end
