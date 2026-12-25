defmodule SureWeb.Router do
  use SureWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {SureWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  get "/up", SureWeb.HealthController, :show

  scope "/", SureWeb do
    pipe_through :browser

    get "/sign-in", SessionController, :new
    post "/sign-in", SessionController, :create
    delete "/sign-out", SessionController, :delete

    live_session :signed_in, on_mount: SureWeb.RequireSignedInUser do
      live "/", DashboardLive
      live "/accounts/:id", AccountLive
      live "/transactions", TransactionsLive
      live "/budgets", BudgetsLive
      live "/bills", BillsLive
      live "/retirement", RetirementLive
      live "/categories", CategoriesLive
      live "/rules", RulesLive
      live "/import", ImportLive
      live "/banks", BanksLive
    end
  end
end
