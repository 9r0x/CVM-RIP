from django.urls import path

from accounts import views

urlpatterns = [
    path("", views.home, name="home"),
    path("login/", views.login_view, name="login"),
    path("whoami/", views.whoami, name="whoami"),
    path("backoffice/", views.backoffice, name="backoffice"),
    path("backoffice/admin/", views.backoffice_admin, name="backoffice_admin"),
]
